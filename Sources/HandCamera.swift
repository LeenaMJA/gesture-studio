import AppKit
import AVFoundation
import Combine
import ImageIO
import SwiftUI
import Vision

struct TrackedHand: Equatable, Identifiable {
    typealias Joint = VNHumanHandPoseObservation.JointName

    enum Side: String, CaseIterable {
        case harmony
        case tremolo
    }

    var id: Side { side }
    let side: Side
    let joints: [Joint: CGPoint]

    static let connections: [(Joint, Joint)] = [
        (.wrist, .thumbCMC), (.thumbCMC, .thumbMP), (.thumbMP, .thumbIP), (.thumbIP, .thumbTip),
        (.wrist, .indexMCP), (.indexMCP, .indexPIP), (.indexPIP, .indexDIP), (.indexDIP, .indexTip),
        (.indexMCP, .middleMCP), (.middleMCP, .middlePIP), (.middlePIP, .middleDIP), (.middleDIP, .middleTip),
        (.middleMCP, .ringMCP), (.ringMCP, .ringPIP), (.ringPIP, .ringDIP), (.ringDIP, .ringTip),
        (.ringMCP, .littleMCP), (.wrist, .littleMCP), (.littleMCP, .littlePIP),
        (.littlePIP, .littleDIP), (.littleDIP, .littleTip)
    ]

    static func project(_ point: CGPoint, frameSize: CGSize, into viewport: CGSize) -> CGPoint {
        guard frameSize.width > 0, frameSize.height > 0 else {
            return CGPoint(x: viewport.width * point.x, y: viewport.height * point.y)
        }
        let scale = max(viewport.width / frameSize.width, viewport.height / frameSize.height)
        let width = frameSize.width * scale
        let height = frameSize.height * scale
        return CGPoint(
            x: (viewport.width - width) / 2 + point.x * width,
            y: (viewport.height - height) / 2 + point.y * height
        )
    }
}

struct HandSample {
    let joints: [TrackedHand.Joint: CGPoint]
    let center: CGPoint
    let fingertipGap: Float?

    func amount(for side: TrackedHand.Side) -> Float? {
        guard let fingertipGap else { return nil }
        switch side {
        case .harmony:
            return Self.smoothStep(fingertipGap, from: 0.24, to: 1.17)
        case .tremolo:
            // A relaxed open hand releases tremolo without requiring a fully spread palm.
            return 1 - Self.smoothStep(fingertipGap, from: 0.22, to: 0.52)
        }
    }

    private static func smoothStep(_ value: Float, from lowerBound: Float, to upperBound: Float) -> Float {
        let amount = min(max((value - lowerBound) / (upperBound - lowerBound), 0), 1)
        return amount * amount * (3 - 2 * amount)
    }

    static func from(
        _ observation: VNHumanHandPoseObservation, frameSize: CGSize, conducting: Bool = false
    ) -> HandSample? {
        guard let recognized = try? observation.recognizedPoints(.all) else { return nil }
        let wristReliable = (recognized[.wrist]?.confidence ?? 0) >= 0.35
        let knuckleReliable = (recognized[.middleMCP]?.confidence ?? 0) >= 0.35
        guard conducting ? wristReliable && knuckleReliable : wristReliable || knuckleReliable else { return nil }
        let joints = recognized.compactMapValues { point -> CGPoint? in
            guard point.confidence >= 0.2 else { return nil }
            return CGPoint(x: 1 - point.location.x, y: 1 - point.location.y)
        }
        if conducting {
            guard let wrist = joints[.wrist], let knuckle = joints[.middleMCP] else { return nil }
            let center = CGPoint(x: (wrist.x + knuckle.x) / 2, y: (wrist.y + knuckle.y) / 2)
            return HandSample(joints: joints, center: center, fingertipGap: nil)
        }
        let reliableJoints = joints.filter { (recognized[$0.key]?.confidence ?? 0) >= 0.35 }
        guard let center = reliableJoints[.middleMCP] ?? reliableJoints[.wrist] else { return nil }
        return HandSample(
            joints: joints,
            center: center,
            fingertipGap: fingertipGap(for: reliableJoints, frameSize: frameSize)
        )
    }

    static func fingertipGap(for points: [TrackedHand.Joint: CGPoint], frameSize: CGSize) -> Float? {
        guard frameSize.width > 0, frameSize.height > 0,
              let thumb = points[.thumbTip], let index = points[.indexTip] else { return nil }
        // Use the same unit for both axes and normalize against the palm to account for depth.
        let aspect = frameSize.width / frameSize.height
        func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
            hypot((first.x - second.x) * aspect, first.y - second.y)
        }
        var palmMeasurements: [CGFloat] = []
        if let wrist = points[.wrist], let middleBase = points[.middleMCP] {
            palmMeasurements.append(distance(wrist, middleBase))
        }
        if let indexBase = points[.indexMCP], let littleBase = points[.littleMCP] {
            palmMeasurements.append(distance(indexBase, littleBase))
        }
        guard let scale = palmMeasurements.max(), scale > 0.020 else { return nil }
        return Float(distance(thumb, index) / scale)
    }
}

struct HandMotion {
    private struct Control {
        var amount: Float = 0
        var center: CGPoint?
        var lastSeen: TimeInterval = -.infinity
    }

    private var harmony = Control()
    private var tremolo = Control()
    private var lastTime: TimeInterval?

    mutating func update(_ samples: [HandSample], at time: TimeInterval) -> (
        hands: [TrackedHand], harmony: Float, tremolo: Float
    ) {
        let elapsed = min(max(time - (lastTime ?? time - 1 / 30), 1 / 120), 0.35)
        lastTime = time

        var harmonySample: HandSample?
        var tremoloSample: HandSample?
        let sorted = samples.sorted { $0.center.x < $1.center.x }
        for sample in sorted {
            if sample.center.x < 0.46 {
                harmonySample = harmonySample ?? sample
            } else if sample.center.x > 0.54 {
                tremoloSample = sample
            } else if let side = nearestSide(to: sample.center, at: time) {
                switch side {
                case .harmony: harmonySample = harmonySample ?? sample
                case .tremolo: tremoloSample = tremoloSample ?? sample
                }
            }
        }

        Self.smooth(&harmony, with: harmonySample, side: .harmony, time: time, elapsed: elapsed)
        Self.smooth(&tremolo, with: tremoloSample, side: .tremolo, time: time, elapsed: elapsed)
        let hands = [
            harmonySample.map { TrackedHand(side: .harmony, joints: $0.joints) },
            tremoloSample.map { TrackedHand(side: .tremolo, joints: $0.joints) }
        ].compactMap { $0 }
        return (hands, harmony.amount, tremolo.amount)
    }

    private func nearestSide(to position: CGPoint, at time: TimeInterval) -> TrackedHand.Side? {
        func distance(from control: Control) -> CGFloat {
            guard let center = control.center, time - control.lastSeen < 0.32 else { return .infinity }
            return hypot(position.x - center.x, position.y - center.y)
        }
        let left = distance(from: harmony)
        let right = distance(from: tremolo)
        guard min(left, right) < 0.20 else { return nil }
        return left <= right ? .harmony : .tremolo
    }

    private static func smooth(
        _ control: inout Control, with sample: HandSample?, side: TrackedHand.Side, time: TimeInterval, elapsed: TimeInterval
    ) {
        let target: Float
        if let sample, let amount = sample.amount(for: side) {
            control.center = sample.center
            control.lastSeen = time
            target = amount
        } else {
            guard time - control.lastSeen >= 0.10 else { return }
            target = 0
        }
        let timeConstant = target == 0 ? 0.105 : 0.078
        control.amount += Float(1 - exp(-elapsed / timeConstant)) * (target - control.amount)
        if control.amount < 0.005 { control.amount = 0 }
    }
}

struct HandFrameCadence {
    private let interval = 1.0 / 30.0
    private let tolerance = 0.001
    private var next = -Double.infinity
    private var last = -Double.infinity
    private var lastArrival = -Double.infinity
    private var usesPresentationTime = true

    mutating func admits(presentationTime: TimeInterval, arrival: TimeInterval) -> Bool {
        let usePresentation = presentationTime.isFinite
        let timestamp = usePresentation ? presentationTime : arrival
        guard timestamp.isFinite else { return false }
        if usePresentation != usesPresentationTime {
            self = HandFrameCadence()
            usesPresentationTime = usePresentation
        }
        if timestamp <= last {
            // Small regressions are old frames. A restarted clock can jump after a capture gap.
            guard timestamp < last - 0.30, arrival > lastArrival + 0.30 else { return false }
            next = -Double.infinity
        }
        last = timestamp
        lastArrival = arrival
        guard timestamp + tolerance >= next else { return false }
        if next.isFinite {
            let elapsedSlots = floor((timestamp + tolerance - next) / interval)
            next += (elapsedSlots + 1) * interval
        } else {
            next = timestamp + interval
        }
        return true
    }
}

final class HandCamera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published private(set) var isRunning = false
    @Published private(set) var isStarting = false
    @Published private(set) var message: String?
    @Published private var tracking = Tracking()

    var harmony: Float { tracking.harmony }
    var tremolo: Float { tracking.tremolo }
    var hands: [TrackedHand] { tracking.hands }
    var conductingHands: [TrackedHand] { tracking.palms }
    var frameSize: CGSize { tracking.frameSize }
    private(set) lazy var conductingUpdates: AnyPublisher<[TrackedHand], Never> =
        $tracking.map(\.palms).removeDuplicates().eraseToAnyPublisher()

    private struct Tracking: Equatable {
        var harmony: Float = 0
        var tremolo: Float = 0
        var hands: [TrackedHand] = []
        var palms: [TrackedHand] = []
        var frameSize: CGSize = .zero
    }

    private struct PendingFrame {
        let run: Int
        let tracking: Tracking
        let trackingUnavailable: Bool
    }

    let session = AVCaptureSession()
    private let captureQueue = DispatchQueue(label: "studio.gesture.capture", qos: .userInitiated)
    private let output = AVCaptureVideoDataOutput()
    private let request: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        return request
    }()
    private var observers: [NSObjectProtocol] = []
    private var generation = 0
    private var captureGeneration: Int?
    private var motion = HandMotion()
    private var cadence = HandFrameCadence()
    private var failedAnalyses = 0
    private var conducting = false
    private let pendingFrameLock = NSLock()
    private var pendingFrame: PendingFrame?
    private var deliveryScheduled = false

    override init() {
        super.init()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: captureQueue)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: nil) {
                [weak self] _ in self?.handleCaptureFailure("The camera disconnected. Restart the camera to reconnect.")
            },
            center.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: nil) {
                [weak self] _ in self?.handleCaptureFailure("The camera was interrupted. Restart the camera to reconnect.")
            }
        ]
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func setConducting(_ enabled: Bool) {
        captureQueue.async { [weak self] in
            guard let self, self.conducting != enabled else { return }
            self.conducting = enabled
            self.motion = HandMotion()
        }
    }

    // The UI calls these methods on the main thread. Capture setup, Vision, and shutdown use one queue.
    func start() {
        guard !isRunning, !isStarting else { return }
        generation += 1
        let run = generation
        isStarting = true
        message = nil

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            activate(run)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self, self.generation == run else { return }
                    if allowed { self.activate(run) }
                    else { self.finishWithPermissionMessage() }
                }
            }
        case .denied, .restricted:
            finishWithPermissionMessage()
        @unknown default:
            isStarting = false
            message = "Camera access is unavailable."
        }
    }

    func stop() {
        generation += 1
        isStarting = false
        isRunning = false
        message = nil
        clearTracking()
        captureQueue.async { [weak self] in self?.stopCapture() }
    }

    private func finishWithPermissionMessage() {
        isStarting = false
        message = "Allow camera access in System Settings → Privacy & Security → Camera."
    }

    private func clearTracking() {
        if tracking != Tracking() { tracking = Tracking() }
    }

    private func activate(_ run: Int) {
        captureQueue.async { [weak self] in
            guard let self else { return }
            self.captureGeneration = run
            self.motion = HandMotion()
            self.cadence = HandFrameCadence()
            self.failedAnalyses = 0
            do {
                try self.configureSession()
                self.session.startRunning()
                guard self.session.isRunning else {
                    throw CameraError.setup("The camera could not start. It may be in use by another app.")
                }
                DispatchQueue.main.async {
                    guard self.generation == run else { return }
                    self.isStarting = false
                    self.isRunning = true
                }
            } catch {
                self.stopCapture()
                self.publishFailure(error.localizedDescription, for: run)
            }
        }
    }

    private func configureSession() throws {
        guard let device = AVCaptureDevice.default(for: .video) else {
            throw CameraError.setup("No camera is connected.")
        }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for existing in session.inputs { session.removeInput(existing) }
        if session.outputs.contains(where: { $0 === output }) { session.removeOutput(output) }
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        guard session.canAddInput(input) else {
            throw CameraError.setup("The selected camera is unavailable.")
        }
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.removeInput(input)
            throw CameraError.setup("The camera cannot provide frames for hand tracking.")
        }
        session.addOutput(output)
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }

    private func stopCapture() {
        captureGeneration = nil
        if session.isRunning { session.stopRunning() }
    }

    private func handleCaptureFailure(_ text: String) {
        captureQueue.async { [weak self] in
            guard let self, let run = self.captureGeneration else { return }
            self.stopCapture()
            self.publishFailure(text, for: run)
        }
    }

    private func publishFailure(_ text: String, for run: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == run else { return }
            self.isRunning = false
            self.isStarting = false
            self.clearTracking()
            self.message = text
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        guard let run = captureGeneration, let format = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let timestamp = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        guard cadence.admits(presentationTime: timestamp, arrival: now) else { return }
        let size = CMVideoFormatDescriptionGetPresentationDimensions(
            format, usePixelAspectRatio: true, useCleanAperture: true
        )
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .up)
        let samples: [HandSample]
        do {
            try handler.perform([request])
            samples = (request.results ?? []).compactMap {
                HandSample.from($0, frameSize: size, conducting: conducting)
            }
            failedAnalyses = 0
        } catch {
            samples = []
            failedAnalyses += 1
        }
        let frame: Tracking
        if conducting {
            // Conducting follows any visible palm, including the center between the two effect zones.
            let palms = samples.sorted { $0.center.x < $1.center.x }.enumerated().map { index, sample in
                TrackedHand(side: index == 0 ? .harmony : .tremolo, joints: sample.joints)
            }
            frame = Tracking(palms: palms, frameSize: size)
        } else {
            let effects = motion.update(samples, at: now)
            frame = Tracking(harmony: effects.harmony, tremolo: effects.tremolo,
                             hands: effects.hands, frameSize: size)
        }
        submit(PendingFrame(run: run, tracking: frame, trackingUnavailable: failedAnalyses >= 15))
    }

    private func submit(_ frame: PendingFrame) {
        pendingFrameLock.lock()
        pendingFrame = frame
        let enqueue = !deliveryScheduled
        deliveryScheduled = true
        pendingFrameLock.unlock()
        if enqueue {
            DispatchQueue.main.async { [weak self] in self?.deliverLatestFrame() }
        }
    }

    private func deliverLatestFrame() {
        pendingFrameLock.lock()
        let latest = pendingFrame
        pendingFrame = nil
        deliveryScheduled = false
        pendingFrameLock.unlock()

        guard let latest, latest.run == generation, isRunning else { return }
        if tracking != latest.tracking { tracking = latest.tracking }
        let status = latest.trackingUnavailable
            ? "Hand tracking is unavailable. Switch to manual controls or restart the camera."
            : nil
        if message != status { message = status }
    }
}

private enum CameraError: LocalizedError {
    case setup(String)

    var errorDescription: String? {
        switch self {
        case .setup(let text): text
        }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> MirroredCameraView {
        let view = MirroredCameraView()
        view.setSession(session)
        return view
    }

    func updateNSView(_ nsView: MirroredCameraView, context: Context) {
        nsView.setSession(session)
    }
}

final class MirroredCameraView: NSView {
    private let preview = AVCaptureVideoPreviewLayer()
    private var startObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        preview.videoGravity = .resizeAspectFill
        layer?.addSublayer(preview)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        if let startObserver { NotificationCenter.default.removeObserver(startObserver) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.frame = bounds
        CATransaction.commit()
    }

    func setSession(_ session: AVCaptureSession) {
        guard preview.session !== session else { return }
        if let startObserver { NotificationCenter.default.removeObserver(startObserver) }
        preview.session = session
        startObserver = NotificationCenter.default.addObserver(
            forName: .AVCaptureSessionDidStartRunning, object: session, queue: .main
        ) { [weak self] _ in self?.mirror() }
        mirror()
    }

    private func mirror() {
        guard let connection = preview.connection, connection.isVideoMirroringSupported else { return }
        if connection.automaticallyAdjustsVideoMirroring {
            connection.automaticallyAdjustsVideoMirroring = false
        }
        if !connection.isVideoMirrored { connection.isVideoMirrored = true }
    }
}
