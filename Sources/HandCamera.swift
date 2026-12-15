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
    @Published private(set) var captureStatus = CaptureStatus()
    @Published private var tracking = Tracking()

    var isRunning: Bool { captureStatus.phase == .running }
    var isStarting: Bool {
        switch captureStatus.phase {
        case .requestingPermission, .starting, .reconnecting: true
        case .idle, .running: false
        }
    }
    var message: String? {
        guard captureStatus.problem != nil || captureStatus.permission == .denied ||
            captureStatus.permission == .restricted else { return nil }
        return captureStatus.detail(for: .camera)
    }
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
    private let backend: HandCameraBackend
    private let notifications: NotificationCenter
    private let captureQueue: DispatchQueue
    private let output = AVCaptureVideoDataOutput()
    private let request: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        return request
    }()
    private var setupObservers: [NSObjectProtocol] = []
    private var runObservers: [NSObjectProtocol] = []
    private var generation = 0
    private let requestLock = NSLock()
    private var requestedRun: Int?
    private var captureGeneration: Int?
    private var captureDeviceID: String?
    private var motion = HandMotion()
    private var cadence = HandFrameCadence()
    private var failedAnalyses = 0
    private var conducting = false
    private let pendingFrameLock = NSLock()
    private var pendingFrame: PendingFrame?
    private var deliveryScheduled = false

    override convenience init() {
        self.init(backend: .live, notifications: .default)
        output.setSampleBufferDelegate(self, queue: captureQueue)
    }

    init(backend: HandCameraBackend, notifications: NotificationCenter,
         captureQueue: DispatchQueue = DispatchQueue(label: "studio.gesture.capture", qos: .userInitiated)) {
        self.backend = backend
        self.notifications = notifications
        self.captureQueue = captureQueue
        super.init()
        output.alwaysDiscardsLateVideoFrames = true
        setupObservers = [
            notifications.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) {
                [weak self] _ in self?.refreshSetup()
            },
            notifications.addObserver(forName: .AVCaptureDeviceWasConnected, object: nil, queue: .main) {
                [weak self] event in
                guard let device = event.object as? AVCaptureDevice, device.hasMediaType(.video) else { return }
                self?.refreshSetup()
            },
            notifications.addObserver(forName: .AVCaptureDeviceWasDisconnected, object: nil, queue: nil) {
                [weak self] event in
                guard let device = event.object as? AVCaptureDevice else { return }
                self?.deviceRemoved(device.uniqueID, wasVideo: device.hasMediaType(.video))
            }
        ]
        refreshSetup()
    }

    deinit {
        for observer in setupObservers + runObservers { notifications.removeObserver(observer) }
    }

    func setConducting(_ enabled: Bool) {
        captureQueue.async { [weak self] in
            guard let self, self.conducting != enabled else { return }
            self.conducting = enabled
            self.motion = HandMotion()
        }
    }

    // Setup state is main-thread only. Capture, Vision, and teardown share the capture queue.
    func refreshSetup() {
        var status = captureStatus
        status.permission = CapturePermission(backend.authorization())
        if status.phase == .running && status.permission != .authorized {
            stop()
            status = captureStatus
            status.permission = CapturePermission(backend.authorization())
        }
        if status.phase != .running {
            status.device = availableDevice()
            if status.problem == .noDevice, case .available = status.device { status.problem = nil }
        }
        updateStatus(status)
    }

    func start() {
        guard !isRunning, !isStarting else { return }
        generation += 1
        let run = generation
        let permission = CapturePermission(backend.authorization())
        let device = availableDevice()
        updateStatus(CaptureStatus(permission: permission, device: device))
        switch permission {
        case .authorized:
            beginCapture(run)
        case .notDetermined:
            guard device != .missing else {
                captureStatus.problem = .noDevice
                return
            }
            captureStatus.phase = .requestingPermission
            backend.requestAccess { [weak self] allowed in
                DispatchQueue.main.async {
                    guard let self, self.generation == run, self.captureStatus.phase == .requestingPermission else {
                        return
                    }
                    if allowed {
                        self.captureStatus.permission = .authorized
                        self.beginCapture(run)
                    } else {
                        let permission = CapturePermission(self.backend.authorization())
                        self.updateStatus(CaptureStatus(permission: permission == .restricted ? .restricted : .denied,
                                                        device: self.availableDevice()))
                    }
                }
            }
        case .denied, .restricted:
            break
        case .unknown:
            captureStatus.problem = .unavailable
        }
    }

    func retry() {
        guard !isStarting, !isRunning || captureStatus.problem != nil else { return }
        if isRunning { stop() }
        start()
    }

    func stop() {
        generation += 1
        requestLock.withLock { requestedRun = nil }
        updateStatus(CaptureStatus(permission: captureStatus.permission, device: availableDevice()))
        clearTracking()
        captureQueue.async { [weak self] in self?.stopCapture() }
    }

    private func availableDevice() -> CaptureDevice {
        backend.defaultDeviceName().map(CaptureDevice.available) ?? .missing
    }

    private func updateStatus(_ status: CaptureStatus) {
        if captureStatus != status { captureStatus = status }
    }

    private func clearTracking() {
        if tracking != Tracking() { tracking = Tracking() }
    }

    private func beginCapture(_ run: Int) {
        let device = availableDevice()
        guard device != .missing else {
            updateStatus(CaptureStatus(permission: .authorized, device: device, problem: .noDevice))
            return
        }
        updateStatus(CaptureStatus(permission: .authorized, device: device, phase: .starting))
        requestLock.withLock { requestedRun = run }
        captureQueue.async { [weak self] in
            guard let self, self.requestLock.withLock({ self.requestedRun == run }) else { return }
            guard self.backend.authorization() == .authorized else {
                self.publishFailure(.unavailable, for: run)
                return
            }
            self.captureGeneration = run
            self.motion = HandMotion()
            self.cadence = HandFrameCadence()
            self.failedAnalyses = 0
            self.observeCapture(for: run)
            do {
                let device = try self.backend.start(self.session, self.output)
                guard self.requestLock.withLock({ self.requestedRun == run }) else {
                    self.stopCapture()
                    return
                }
                self.captureDeviceID = device.id
                DispatchQueue.main.async {
                    guard self.generation == run else { return }
                    self.updateStatus(CaptureStatus(permission: .authorized, device: .available(device.name), phase: .running))
                }
            } catch {
                self.stopCapture()
                self.publishFailure(Self.captureProblem(for: error), for: run)
            }
        }
    }

    private func observeCapture(for run: Int) {
        runObservers = [
            notifications.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: nil) {
                [weak self] event in
                let problem = Self.captureProblem(for: event.userInfo?[AVCaptureSessionErrorKey] as? Error)
                self?.handleCaptureFailure(problem, for: run)
            },
            notifications.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: nil) {
                [weak self] _ in self?.handleCaptureFailure(.interrupted, for: run)
            },
            notifications.addObserver(forName: .AVCaptureSessionDidStopRunning, object: session, queue: nil) {
                [weak self] _ in self?.handleCaptureFailure(.interrupted, for: run)
            }
        ]
    }

    private func stopCapture() {
        for observer in runObservers { notifications.removeObserver(observer) }
        runObservers.removeAll()
        let wasRequested = captureGeneration != nil
        captureGeneration = nil
        captureDeviceID = nil
        if wasRequested { backend.stop(session) }
    }

    private func deviceRemoved(_ id: String, wasVideo: Bool) {
        captureQueue.async { [weak self] in
            guard let self else { return }
            if self.captureDeviceID == id, let run = self.captureGeneration {
                self.stopCapture()
                self.publishFailure(.disconnected, for: run)
            } else if wasVideo {
                DispatchQueue.main.async { [weak self] in self?.refreshSetup() }
            }
        }
    }

    private func handleCaptureFailure(_ problem: CaptureProblem, for run: Int) {
        captureQueue.async { [weak self] in
            guard let self, self.captureGeneration == run else { return }
            self.stopCapture()
            self.publishFailure(problem, for: run)
        }
    }

    private func publishFailure(_ problem: CaptureProblem, for run: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == run else { return }
            self.requestLock.withLock { self.requestedRun = nil }
            let permission = CapturePermission(self.backend.authorization())
            self.updateStatus(CaptureStatus(permission: permission, device: self.availableDevice(), problem: problem))
            self.clearTracking()
        }
    }

    private static func captureProblem(for error: Error?) -> CaptureProblem {
        if let failure = error as? HandCameraBackend.Failure { return failure.problem }
        let native = error as NSError?
        if native?.domain == AVFoundationErrorDomain {
            switch native?.code {
            case AVError.Code.deviceWasDisconnected.rawValue, AVError.Code.deviceNotConnected.rawValue: return .disconnected
            case AVError.Code.deviceInUseByAnotherApplication.rawValue: return .unavailable
            default: break
            }
        }
        return error.map { .failed($0.localizedDescription) } ?? .interrupted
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
        let problem: CaptureProblem? = latest.trackingUnavailable ? .trackingUnavailable : nil
        if captureStatus.problem != problem { captureStatus.problem = problem }
    }
}

struct HandCameraBackend {
    struct Device {
        let id: String
        let name: String
    }

    struct Failure: Error {
        let problem: CaptureProblem
    }

    let authorization: () -> AVAuthorizationStatus
    let requestAccess: (@escaping (Bool) -> Void) -> Void
    let defaultDeviceName: () -> String?
    let start: (AVCaptureSession, AVCaptureVideoDataOutput) throws -> Device
    let stop: (AVCaptureSession) -> Void

    static let live = HandCameraBackend(
        authorization: { AVCaptureDevice.authorizationStatus(for: .video) },
        requestAccess: { AVCaptureDevice.requestAccess(for: .video, completionHandler: $0) },
        defaultDeviceName: { AVCaptureDevice.default(for: .video)?.localizedName },
        start: startSession,
        stop: { $0.stopRunning() }
    )

    private static func startSession(_ session: AVCaptureSession, _ output: AVCaptureVideoDataOutput) throws -> Device {
        guard let device = AVCaptureDevice.default(for: .video) else { throw Failure(problem: .noDevice) }
        let input = try AVCaptureDeviceInput(device: device)
        try configure(session, output: output, input: input)
        session.startRunning()
        guard session.isRunning else { throw Failure(problem: .unavailable) }
        return Device(id: device.uniqueID, name: device.localizedName)
    }

    private static func configure(_ session: AVCaptureSession, output: AVCaptureVideoDataOutput,
                                  input: AVCaptureDeviceInput) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for existing in session.inputs { session.removeInput(existing) }
        if session.outputs.contains(where: { $0 === output }) { session.removeOutput(output) }
        if session.canSetSessionPreset(.vga640x480) { session.sessionPreset = .vga640x480 }
        guard session.canAddInput(input) else { throw Failure(problem: .unavailable) }
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.removeInput(input)
            throw Failure(problem: .failed("This camera could not supply video frames."))
        }
        session.addOutput(output)
        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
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
