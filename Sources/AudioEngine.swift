import AVFoundation
import AudioToolbox
import Combine
import CoreAudio
import Foundation

final class VocalAudio: ObservableObject {
    enum Source: Equatable {
        case idle
        case mic
        case demo
        case hand
    }

    struct Telemetry: Equatable {
        var level: Float = 0
        var inputLevel: Float = 0
        var harmonyLevel: Float = 0
        var inputNote: Int?
        var upperHarmonyNote: Int?
        var lowerHarmonyNote: Int?
        var arrangement: LiveArrangementSnapshot = .idle
        var conductorLevel: Float = 1
    }

    @Published private(set) var source: Source = .idle
    @Published private(set) var isStarting = false
    @Published private(set) var message: String?
    @Published private(set) var inputDeviceName: String?
    @Published private(set) var isMonitorMuted = false
    @Published private(set) var telemetry = Telemetry()

    var level: Float { telemetry.level }
    var inputLevel: Float { telemetry.inputLevel }
    var harmonyLevel: Float { telemetry.harmonyLevel }
    var inputNote: Int? { telemetry.inputNote }
    var upperHarmonyNote: Int? { telemetry.upperHarmonyNote }
    var lowerHarmonyNote: Int? { telemetry.lowerHarmonyNote }
    var arrangement: LiveArrangementSnapshot { telemetry.arrangement }
    var conductorLevel: Float { telemetry.conductorLevel }

    private var generation = 0
    private let parameters = VocalParameters()
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var demoBuffer: AVAudioPCMBuffer?
    private var meterTimer: Timer?
    private var routeObserver: NSObjectProtocol?
    private var routeRecoveryWork: DispatchWorkItem?
    private var lastRouteRecovery: TimeInterval?
    private var monitorLevel: Float = 0.40
    private var requestedMonitorMute = false
    private var speakerGuardActive = false
    private var usingInternalSpeakers = false
    private var outputRoutePollsRemaining = VocalAudio.outputRoutePolls

    private static let telemetryFrequency = 30.0
    private static let outputRoutePolls = 6

    private static let speakerGuardMessage =
        "Monitoring starts muted on the Mac’s speakers to avoid feedback. Connect headphones or unmute at low volume."

    func setMonitorLevel(_ level: Float) {
        monitorLevel = level.isFinite ? min(1, max(0, level)) : 0
        updateMonitorGain()
    }

    func setMonitorMuted(_ muted: Bool) {
        requestedMonitorMute = muted
        if speakerGuardActive {
            speakerGuardActive = false
            if message == Self.speakerGuardMessage { message = nil }
        }
        updateMonitorGain()
    }

    func setEffects(harmony: Float, tremolo: Float, rate: Float) {
        parameters.set(harmony: harmony, tremolo: tremolo, rate: rate)
    }

    func setVoicing(_ voicing: LiveHarmonyVoicing) {
        parameters.setVoicing(voicing)
    }

    func setChord(pitchMask: UInt16?) {
        parameters.setChord(pitchMask: pitchMask)
    }

    func setConductor(enabled: Bool, level: Float, tonic: Int, minor: Bool, tempo: Float) {
        parameters.setConductor(enabled: enabled, level: level, tonic: tonic, minor: minor, tempo: tempo)
        if engine == nil {
            publishTelemetry(Telemetry(conductorLevel: parameters.conductor.outputLevel))
        }
    }

    func startMic() {
        guard source != .mic, !isStarting else { return }
        let request = newRequest()
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            open(.mic, request: request)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.generation == request else { return }
                    if granted {
                        self.open(.mic, request: request)
                    } else {
                        self.fail("Microphone access is off. Enable it in System Settings → Privacy & Security → Microphone.")
                    }
                }
            }
        case .denied, .restricted:
            fail("Microphone access is off. Enable it in System Settings → Privacy & Security → Microphone.")
        @unknown default:
            fail("This Mac could not confirm microphone access.")
        }
    }

    func startDemo() {
        guard source != .demo, !isStarting else { return }
        open(.demo, request: newRequest())
    }

    func startHand() {
        guard source != .hand, !isStarting else { return }
        open(.hand, request: newRequest())
    }

    func setHandNote(_ note: Int?) {
        parameters.setHandNote(note)
    }

    func stop() {
        generation += 1
        requestedMonitorMute = false
        parameters.setHandNote(nil)
        closeGraph()
        isStarting = false
        message = nil
    }

    private func newRequest(isRecovery: Bool = false) -> Int {
        generation += 1
        if !isRecovery {
            lastRouteRecovery = nil
            requestedMonitorMute = false
            parameters.setHandNote(nil)
        }
        closeGraph()
        isStarting = true
        message = nil
        return generation
    }

    private func open(_ desired: Source, request: Int) {
        VocalEffectUnit.instantiate { [weak self] unit, error in
            DispatchQueue.main.async {
                guard let self, self.generation == request else { return }
                guard let unit, unit.auAudioUnit is VocalEffectUnit else {
                    self.fail(error?.localizedDescription ?? "The vocal effects could not start.")
                    return
                }
                self.connect(desired, unit: unit, request: request)
            }
        }
    }

    private func connect(_ desired: Source, unit: AVAudioUnit, request: Int) {
        let graph = AVAudioEngine()
        let output = graph.outputNode.outputFormat(forBus: 0)
        guard output.channelCount > 0, output.sampleRate.isFinite, output.sampleRate > 0 else {
            fail("No audio output is available. Check your Mac’s sound output.")
            return
        }

        let input: AVAudioNode
        let format: AVAudioFormat
        var demoPlayer: AVAudioPlayerNode?
        switch desired {
        case .mic:
            let microphone = graph.inputNode
            format = microphone.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate.isFinite, format.sampleRate >= 8_000 else {
                fail("No compatible microphone is available. Check your Mac’s sound input.")
                return
            }
            inputDeviceName = Self.selectedInputDeviceName()
            input = microphone
        case .demo:
            guard let buffer = demoBuffer ?? Self.makeDemo() else {
                fail("The demo could not load.")
                return
            }
            demoBuffer = buffer
            let player = AVAudioPlayerNode()
            graph.attach(player)
            demoPlayer = player
            input = player
            format = buffer.format
        case .hand:
            guard output.sampleRate >= 8_000,
                  let mono = AVAudioFormat(standardFormatWithSampleRate: output.sampleRate, channels: 1) else {
                fail("The selected sound output does not support Hand lead.")
                return
            }
            // Drive the effect from an output-only graph. Accessing graph.inputNode would enable capture.
            let clock = AVAudioSourceNode(format: mono) { isSilence, _, frameCount, outputData in
                isSilence.pointee = true
                for buffer in UnsafeMutableAudioBufferListPointer(outputData) {
                    if let data = buffer.mData {
                        memset(data, 0, Int(frameCount) * MemoryLayout<Float>.size)
                    }
                }
                return noErr
            }
            graph.attach(clock)
            input = clock
            format = mono
        case .idle:
            return
        }

        do {
            try Self.connectGraph(
                graph, input: input, format: format, unit: unit, parameters: parameters, handLead: desired == .hand
            )
            graph.prepare()
            try graph.start()
        } catch {
            fail("Audio could not start: \(error.localizedDescription)")
            return
        }

        engine = graph
        player = demoPlayer
        usingInternalSpeakers = desired == .mic && Self.outputUsesInternalSpeakers()
        speakerGuardActive = usingInternalSpeakers
        if speakerGuardActive { message = Self.speakerGuardMessage }
        source = desired
        updateMonitorGain()
        isStarting = false

        if let demoPlayer, let demoBuffer {
            demoPlayer.scheduleBuffer(demoBuffer, at: nil, options: .loops)
            demoPlayer.play()
        }

        let timer = Timer(timeInterval: 1 / Self.telemetryFrequency, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.refreshSpeakerRouteIfDue()
            self.refreshTelemetry()
        }
        // Keep metering and speaker protection responsive during slider drags.
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
        routeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: graph,
            queue: .main
        ) { [weak self, weak graph] _ in
            guard let self, let graph else { return }
            self.handleRouteChange(graph, source: desired, request: request)
        }
    }

    private func refreshTelemetry() {
        let notes = parameters.notes
        publishTelemetry(Telemetry(
            level: Self.falloff(parameters.level, previous: level),
            inputLevel: Self.falloff(parameters.inputLevel, previous: inputLevel),
            harmonyLevel: Self.falloff(parameters.harmonyLevel, previous: harmonyLevel),
            inputNote: notes.input,
            upperHarmonyNote: notes.upper,
            lowerHarmonyNote: notes.lower,
            arrangement: parameters.arrangement,
            conductorLevel: parameters.actualConductorLevel
        ))
    }

    private func publishTelemetry(_ next: Telemetry) {
        if telemetry != next { telemetry = next }
    }

    private static func falloff(_ current: Float, previous: Float) -> Float {
        let level = max(current, previous * 0.80)
        return level >= 0.001 ? level : 0
    }

    private func refreshSpeakerRouteIfDue() {
        guard source == .mic else { return }
        outputRoutePollsRemaining -= 1
        guard outputRoutePollsRemaining == 0 else { return }
        outputRoutePollsRemaining = Self.outputRoutePolls
        // A same-rate headphone jack transition may not notify the audio engine.
        let usesSpeakers = Self.outputUsesInternalSpeakers()
        guard usesSpeakers != usingInternalSpeakers else { return }
        usingInternalSpeakers = usesSpeakers
        speakerGuardActive = usesSpeakers
        if usesSpeakers {
            message = Self.speakerGuardMessage
        } else if message == Self.speakerGuardMessage {
            message = nil
        }
        updateMonitorGain()
    }

    private func updateMonitorGain() {
        isMonitorMuted = requestedMonitorMute || speakerGuardActive
        guard engine != nil, routeRecoveryWork == nil, !isMonitorMuted else {
            parameters.setMonitorGain(0)
            return
        }
        let level: Float
        switch source {
        case .mic: level = monitorLevel * (usingInternalSpeakers ? 0.30 : 1)
        case .hand: level = 0.82
        case .idle, .demo: level = 1
        }
        parameters.setMonitorGain(level)
    }

    private func handleRouteChange(_ graph: AVAudioEngine, source desired: Source, request: Int) {
        guard engine === graph, generation == request, source == desired else { return }
        parameters.setMonitorGain(0)
        guard routeRecoveryWork == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastRouteRecovery, now - lastRouteRecovery < 4 {
            generation += 1
            fail("Audio stopped because the device changed repeatedly. Check your sound output, then start Live again.")
            return
        }
        message = "Reconnecting to the audio device…"
        let work = DispatchWorkItem { [weak self, weak graph] in
            guard let self, let graph, self.engine === graph, self.generation == request else { return }
            self.routeRecoveryWork = nil
            self.lastRouteRecovery = ProcessInfo.processInfo.systemUptime
            self.open(desired, request: self.newRequest(isRecovery: true))
        }
        routeRecoveryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
    }

    static func connectGraph(
        _ graph: AVAudioEngine, input: AVAudioNode, format: AVAudioFormat, unit: AVAudioUnit,
        parameters: VocalParameters, handLead: Bool = false
    ) throws {
        guard let effect = unit.auAudioUnit as? VocalEffectUnit,
              let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else {
            throw CocoaError(.featureUnsupported)
        }
        let inputMixer = AVAudioMixerNode()
        effect.parameters = parameters
        effect.handLead = handLead
        graph.attach(inputMixer)
        graph.attach(unit)
        graph.connect(input, to: inputMixer, format: format)
        graph.connect(inputMixer, to: unit, format: mono)
        graph.connect(unit, to: graph.mainMixerNode, format: mono)
    }

    static func selectedInputDeviceName() -> String? {
        guard let device = defaultDevice(kAudioHardwarePropertyDefaultInputDevice) else { return nil }
        return deviceName(device)
    }

    static func outputUsesInternalSpeakers() -> Bool {
        guard let device = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
              audioProperty(device, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
        else { return false }

        let dataSource = audioProperty(device, kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput)
        // IOKit’s well-known port subtype values: internal speaker, headphones, and line out.
        switch dataSource {
        case 0x6973706B: return true
        case 0x6864706E, 0x6C696E65: return false
        default: break
        }
        guard let name = deviceName(device)?.lowercased() else { return false }
        return name == "internal speakers" || name == "built-in speakers"
            || (name.hasSuffix(" speakers") && ["macbook", "imac", "mac mini", "mac studio", "mac pro"]
                .contains(where: { name.hasPrefix($0) }))
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        let device = audioProperty(AudioObjectID(kAudioObjectSystemObject), selector)
        return device == kAudioObjectUnknown ? nil : device
    }

    private static func audioProperty(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var selection = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &selection, 0, nil, &size, &value) == noErr,
              size == UInt32(MemoryLayout<UInt32>.size) else { return nil }
        return value
    }

    private static func deviceName(_ device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr,
              let displayName = name?.takeRetainedValue() else { return nil }
        return displayName as String
    }

    private func closeGraph() {
        parameters.setMonitorGain(0)
        routeRecoveryWork?.cancel()
        routeRecoveryWork = nil
        if let routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
        routeObserver = nil
        meterTimer?.invalidate()
        meterTimer = nil
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        usingInternalSpeakers = false
        speakerGuardActive = false
        outputRoutePollsRemaining = Self.outputRoutePolls
        isMonitorMuted = requestedMonitorMute
        parameters.resetLevel()
        publishTelemetry(Telemetry(conductorLevel: parameters.conductor.outputLevel))
        inputDeviceName = nil
        source = .idle
    }

    private func fail(_ explanation: String) {
        closeGraph()
        isStarting = false
        message = explanation
    }

    deinit {
        routeRecoveryWork?.cancel()
        if let routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
        meterTimer?.invalidate()
        engine?.stop()
    }

    // The bundled lead provides a vocal source without a microphone.
    private static func makeDemo() -> AVAudioPCMBuffer? {
        guard let url = StudioDemo.lead(),
              let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.length > 0, file.length <= AVAudioFramePosition(AVAudioFrameCount.max),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
        do {
            try file.read(into: buffer)
            return buffer.frameLength > 0 ? buffer : nil
        } catch {
            return nil
        }
    }
}

final class VocalParameters: @unchecked Sendable {
    struct ConductorSettings {
        let enabled: Bool
        let level: Float
        let tonic: Int
        let minor: Bool
        let tempo: Float

        var outputLevel: Float { enabled ? level : 1 }
    }

    private let harmonyBits = AtomicSample(0)
    private let tremoloBits = AtomicSample(0)
    private let rateBits = AtomicSample(5)
    private let levelBits = AtomicSample(0)
    private let inputLevelBits = AtomicSample(0)
    private let harmonyLevelBits = AtomicSample(0)
    private let noteBits = AtomicSample(0)
    private let voicingBits = AtomicSample(0)
    private let chordBits = AtomicSample(0)
    private let monitorBits = AtomicSample(1)
    private let handNoteBits = AtomicSample(0)
    private let conductorBits = AtomicSample(Float((511 << 14) | (96 << 6)))
    private let conductorMeterBits = AtomicSample(1)
    private let arrangementStatusBits = AtomicSample(0)
    private let arrangementBassBits = AtomicSample(0)
    private let arrangementKeysBits = AtomicSample(0)
    private let arrangementBeatBits = AtomicSample(0)
    private let arrangementBeatProgressBits = AtomicSample(0)
    private let arrangementStringsBits = AtomicSample(0)
    private let arrangementReplyBits = AtomicSample(0)
    private let arrangementReplyNoteBits = AtomicSample(0)

    var harmony: Float { harmonyBits.value }
    var tremolo: Float { tremoloBits.value }
    var rate: Float { rateBits.value }
    var level: Float { levelBits.value }
    var inputLevel: Float { inputLevelBits.value }
    var harmonyLevel: Float { harmonyLevelBits.value }
    var monitorGain: Float { monitorBits.value }
    var handNote: Int? {
        let value = Int(handNoteBits.value)
        return value == 0 ? nil : value - 1
    }
    var actualConductorLevel: Float { conductorMeterBits.value }
    var conductor: ConductorSettings {
        // A single atomic keeps a new key, tempo and gesture target in the same render frame.
        let packed = Int(conductorBits.value)
        return ConductorSettings(
            enabled: packed & 1 != 0,
            level: Float((packed >> 14) & 0x1FF) / 511,
            tonic: (packed >> 2) & 0xF,
            minor: packed & 2 != 0,
            tempo: Float((packed >> 6) & 0xFF)
        )
    }
    var arrangement: LiveArrangementSnapshot {
        let packed = Int(arrangementStatusBits.value)
        let root = packed & 0xF
        let mask = UInt16((packed >> 9) & 0xFFF)
        let reply = Int(arrangementReplyNoteBits.value)
        return LiveArrangementSnapshot(
            chordRoot: root == 0 ? nil : root - 1,
            chordMinor: packed & 0x10 != 0,
            chordMask: mask == 0 ? nil : mask,
            beat: (packed >> 5) & 7,
            bassLevel: arrangementBassBits.value,
            keysLevel: arrangementKeysBits.value,
            beatLevel: arrangementBeatBits.value,
            isFollowing: packed & 0x100 != 0,
            beatProgress: arrangementBeatProgressBits.value,
            stringsLevel: arrangementStringsBits.value,
            replyLevel: arrangementReplyBits.value,
            replyNote: reply == 0 ? nil : reply - 1
        )
    }
    var notes: (input: Int?, upper: Int?, lower: Int?) {
        let value = Int(noteBits.value)
        func note(_ shift: Int) -> Int? {
            let midi = (value >> shift) & 0xFF
            return midi == 0 ? nil : midi - 1
        }
        return (note(0), note(8), note(16))
    }

    var voicing: LiveHarmonyVoicing {
        let value = Int(voicingBits.value)
        let tonic = (value >> 2) & 0xF
        let minor = value & 0x40 != 0
        switch value & 0b11 {
        case 1: return .diatonicThird(tonic: tonic, minor: minor)
        case 2: return .diatonicPair(tonic: tonic, minor: minor)
        case 3: return .chordTones
        default: return .fifth
        }
    }
    var chordMask: UInt16? {
        let mask = UInt16(chordBits.value)
        return mask == 0 ? nil : mask
    }

    func set(harmony: Float, tremolo: Float, rate: Float) {
        harmonyBits.value = Self.clamp(harmony, low: 0, high: 1)
        tremoloBits.value = Self.clamp(tremolo, low: 0, high: 1)
        rateBits.value = Self.clamp(rate, low: 1, high: 16)
    }

    func setVoicing(_ voicing: LiveHarmonyVoicing) {
        func encode(_ mode: Int, tonic: Int, minor: Bool) -> Float {
            let pitchClass = (tonic % 12 + 12) % 12
            return Float((pitchClass << 2) | (minor ? 0x40 : 0) | mode)
        }
        switch voicing {
        case .fifth:
            voicingBits.value = 0
        case let .diatonicThird(tonic, minor):
            voicingBits.value = encode(1, tonic: tonic, minor: minor)
        case let .diatonicPair(tonic, minor):
            voicingBits.value = encode(2, tonic: tonic, minor: minor)
        case .chordTones:
            voicingBits.value = 3
        }
    }

    func setChord(pitchMask: UInt16?) {
        chordBits.value = Float((pitchMask ?? 0) & 0xFFF)
    }

    func setMonitorGain(_ gain: Float) {
        monitorBits.value = Self.clamp(gain, low: 0, high: 1)
    }

    func setHandNote(_ note: Int?) {
        if let note, (0...127).contains(note) {
            handNoteBits.value = Float(note + 1)
        } else {
            handNoteBits.value = 0
        }
    }

    func setConductor(enabled: Bool, level: Float, tonic: Int, minor: Bool, tempo: Float) {
        let key = (tonic % 12 + 12) % 12
        let tempoCode = Int(Self.clamp(tempo, low: 45, high: 200).rounded())
        let levelCode = Int((Self.clamp(level, low: 0, high: 1) * 511).rounded())
        conductorBits.value = Float(
            (levelCode << 14) | (tempoCode << 6) | (key << 2) | (minor ? 2 : 0) | (enabled ? 1 : 0)
        )
    }

    func measureArrangement(_ snapshot: LiveArrangementSnapshot, conductorLevel: Float) {
        let root = snapshot.chordRoot.map { min(11, max(0, $0)) + 1 } ?? 0
        let beat = min(4, max(0, snapshot.beat))
        let mask = Int((snapshot.chordMask ?? 0) & 0xFFF)
        arrangementBassBits.value = snapshot.bassLevel
        arrangementKeysBits.value = snapshot.keysLevel
        arrangementBeatBits.value = snapshot.beatLevel
        arrangementBeatProgressBits.value = snapshot.beatProgress
        arrangementStringsBits.value = snapshot.stringsLevel
        arrangementReplyBits.value = snapshot.replyLevel
        arrangementReplyNoteBits.value = Float(snapshot.replyNote.map { min(127, max(0, $0)) + 1 } ?? 0)
        conductorMeterBits.value = conductorLevel
        arrangementStatusBits.value = Float(
            (mask << 9) | (snapshot.isFollowing ? 0x100 : 0) | (beat << 5)
                | (snapshot.chordMinor ? 0x10 : 0) | root
        )
    }

    func measure(output: Float, input: Float, harmony: Float, inputNote: Int?, upper: Int?, lower: Int?) {
        levelBits.value = output
        inputLevelBits.value = input
        harmonyLevelBits.value = harmony
        func encode(_ note: Int?) -> Int {
            guard let note, (0...127).contains(note) else { return 0 }
            return note + 1
        }
        noteBits.value = Float(encode(inputNote) | (encode(upper) << 8) | (encode(lower) << 16))
    }

    func resetLevel() {
        measure(output: 0, input: 0, harmony: 0, inputNote: nil, upper: nil, lower: nil)
        measureArrangement(.idle, conductorLevel: conductor.outputLevel)
    }

    private static func clamp(_ value: Float, low: Float, high: Float) -> Float {
        value.isFinite ? min(high, max(low, value)) : low
    }
}

private final class AtomicSample {
    private let bits: UnsafeMutablePointer<UInt32>

    init(_ sample: Float) {
        bits = .allocate(capacity: 1)
        bits.initialize(to: sample.bitPattern)
    }

    deinit {
        bits.deallocate()
    }

    var value: Float {
        get { Float(bitPattern: gesture_studio_relaxed_load(bits)) }
        set { gesture_studio_relaxed_store(bits, newValue.bitPattern) }
    }
}

final class VocalEffectUnit: AUAudioUnit {
    private static let component = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: 0x47766f78, // Gvox
        componentManufacturer: 0x47737472, // Gstr
        componentFlags: 0,
        componentFlagsMask: 0
    )

    private static let registered: Void = {
        AUAudioUnit.registerSubclass(
            VocalEffectUnit.self,
            as: component,
            name: "Gesture Studio: Vocal Effects",
            version: 1
        )
    }()

    static func instantiate(_ completion: @escaping (AVAudioUnit?, Error?) -> Void) {
        _ = registered
        AVAudioUnit.instantiate(with: component, options: [], completionHandler: completion)
    }

    static func supports(_ format: AVAudioFormat) -> Bool {
        format.commonFormat == .pcmFormatFloat32 && !format.isInterleaved &&
            (1...16).contains(format.channelCount) && format.sampleRate >= 8_000
    }

    var parameters = VocalParameters()
    var handLead = false
    private var inputs: AUAudioUnitBusArray!
    private var outputs: AUAudioUnitBusArray!
    private var processor: VocalDSP?

    override var inputBusses: AUAudioUnitBusArray { inputs }
    override var outputBusses: AUAudioUnitBusArray { outputs }
    override var canProcessInPlace: Bool { true }
    override var tailTime: TimeInterval { 0.08 }

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let input = try AUAudioUnitBus(format: format)
        let output = try AUAudioUnitBus(format: format)
        input.maximumChannelCount = 16
        output.maximumChannelCount = 16
        inputs = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [input])
        outputs = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [output])
    }

    override func shouldChange(to format: AVAudioFormat, for bus: AUAudioUnitBus) -> Bool {
        Self.supports(format)
    }

    override func allocateRenderResources() throws {
        let inputFormat = inputBusses[0].format
        let outputFormat = outputBusses[0].format
        guard Self.supports(inputFormat), inputFormat == outputFormat else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        try super.allocateRenderResources()
        processor = VocalDSP(
            parameters: parameters,
            sampleRate: inputFormat.sampleRate,
            channels: Int(inputFormat.channelCount),
            maxFrames: Int(maximumFramesToRender), handLead: handLead
        )
    }

    override func deallocateRenderResources() {
        super.deallocateRenderResources()
        processor = nil
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        // The host may fetch this closure before allocating render resources.
        { [unowned self] flags, timestamp, frameCount, _, outputData, _, pullInput in
            guard let pullInput, let processor = self.processor else {
                return kAudioUnitErr_Uninitialized
            }
            let count = Int(frameCount)
            guard count <= processor.maxFrames else { return kAudioUnitErr_TooManyFramesToProcess }

            let list = UnsafeMutableAudioBufferListPointer(outputData)
            guard list.count == processor.channels else { return kAudioUnitErr_FormatNotSupported }
            for channel in 0..<list.count where list[channel].mData == nil {
                list[channel].mData = UnsafeMutableRawPointer(processor.scratch.advanced(by: channel * processor.maxFrames))
                list[channel].mDataByteSize = UInt32(count * MemoryLayout<Float>.size)
            }

            let status = pullInput(flags, timestamp, frameCount, 0, outputData)
            guard status == noErr else { return status }
            if flags.pointee.contains(.unitRenderAction_OutputIsSilence) {
                for channel in 0..<list.count {
                    if let pointer = list[channel].mData {
                        memset(pointer, 0, count * MemoryLayout<Float>.size)
                    }
                }
            }
            processor.process(list, frames: count)
            flags.pointee.remove(.unitRenderAction_OutputIsSilence)
            return noErr
        }
    }
}

/// Mix an immediate lead with pitch-synchronous harmonies and sample-smoothed effects.
final class VocalDSP {
    let channels: Int
    let maxFrames: Int
    let scratch: UnsafeMutablePointer<Float>

    private let parameters: VocalParameters
    private let buffers: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>
    private let mono: UnsafeMutablePointer<Float>
    private let upper: UnsafeMutablePointer<Float>
    private let lower: UnsafeMutablePointer<Float>
    private let shifter: LiveFormantShifter?
    private let handVoice: HandLeadVoice?
    private let arrangementRenderer: LiveArrangement
    private let controlStep: Float
    private let conductorStep: Float
    private let highPassPole: Float
    private let lowPassStep: Float
    private let inverseRate: Double
    private let pitchUpdateFrames: Int
    private let monitorAttackStep: Float
    private let monitorReleaseStep: Float
    private var framesUntilPitchUpdate = 0
    private var monitorGain: Float
    private var conductorGain: Float
    private var displayedArrangement = false
    private var selectedVoicing: LiveHarmonyVoicing = .fifth
    private var selectedChord: UInt16?
    private var selectedNote: Int?
    private var intervals = LiveHarmonyIntervals(upper: nil, lower: nil)
    private var lastUpperPitch: Int?
    private var lastLowerPitch: Int?
    private var upperGain: Float = 0
    private var lowerGain: Float = 0
    private var lastWetInput: Float = 0
    private var wetHighPass: Float = 0
    private var wetLowPass: Float = 0
    private var tremoloPhase = 0.0
    private var tremolo: Float = 0
    private var rate: Float

    init(parameters: VocalParameters, sampleRate: Double, channels: Int, maxFrames: Int, handLead: Bool = false) {
        self.parameters = parameters
        self.channels = channels
        self.maxFrames = maxFrames
        inverseRate = 1 / sampleRate
        controlStep = Float(1 - exp(-1 / (sampleRate * 0.028)))
        conductorStep = Float(1 - exp(-1 / (sampleRate * 0.015)))
        highPassPole = Float(exp(-2 * Double.pi * 72 / sampleRate))
        lowPassStep = Float(1 - exp(-2 * Double.pi * min(7_500, sampleRate * 0.44) / sampleRate))
        pitchUpdateFrames = max(1, Int((sampleRate * 0.005).rounded()))
        monitorAttackStep = Float(1 / (sampleRate * 0.018))
        monitorReleaseStep = Float(1 / (sampleRate * 0.004))
        monitorGain = parameters.monitorGain
        conductorGain = handLead ? parameters.conductor.level : parameters.conductor.outputLevel
        rate = parameters.rate
        shifter = handLead ? nil : LiveFormantShifter(sampleRate: sampleRate, maximumFrames: maxFrames)
        handVoice = handLead ? HandLeadVoice(sampleRate: sampleRate) : nil
        arrangementRenderer = LiveArrangement(sampleRate: sampleRate)
        scratch = .allocate(capacity: maxFrames * channels)
        scratch.initialize(repeating: 0, count: maxFrames * channels)
        buffers = .allocate(capacity: channels)
        buffers.initialize(repeating: nil, count: channels)
        mono = .allocate(capacity: maxFrames)
        mono.initialize(repeating: 0, count: maxFrames)
        upper = .allocate(capacity: maxFrames)
        upper.initialize(repeating: 0, count: maxFrames)
        lower = .allocate(capacity: maxFrames)
        lower.initialize(repeating: 0, count: maxFrames)
    }

    deinit {
        buffers.deinitialize(count: channels)
        buffers.deallocate()
        scratch.deallocate()
        mono.deallocate()
        upper.deallocate()
        lower.deallocate()
    }

    func process(_ list: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard frames > 0 else { return }
        for channel in 0..<channels {
            buffers[channel] = list[channel].mData?.assumingMemoryBound(to: Float.self)
        }
        if let handVoice {
            processHand(handVoice, frames: frames)
        } else if let shifter {
            processVocal(shifter, frames: frames)
        }
    }

    private func processHand(_ voice: HandLeadVoice, frames: Int) {
        let note = parameters.handNote
        let conductor = parameters.conductor
        voice.setNote(note)
        arrangementRenderer.update(note: note, enabled: conductor.enabled, tonic: conductor.tonic,
                                   minor: conductor.minor, tempo: conductor.tempo)
        let renderArrangement = conductor.enabled || arrangementRenderer.hasTail

        var inputEnergy: Float = 0
        var outputEnergy: Float = 0
        for frame in 0..<frames {
            let lead = voice.nextSample()
            inputEnergy += lead * lead
            let band = renderArrangement ? arrangementRenderer.nextSample() : 0
            rampOutputGain(conductorLevel: conductor.level)
            let sample = Self.limit((lead + band) * conductorGain) * monitorGain
            outputEnergy += sample * sample
            for channel in 0..<channels {
                buffers[channel]?[frame] = sample
            }
        }
        parameters.measure(output: Self.meter(outputEnergy, count: frames),
                           input: Self.meter(inputEnergy, count: frames), harmony: 0, inputNote: note,
                           upper: nil, lower: nil)
        parameters.measureArrangement(conductor.enabled ? arrangementRenderer.snapshot : .idle,
                                      conductorLevel: conductorGain)
    }

    private func processVocal(_ shifter: LiveFormantShifter, frames: Int) {
        // Copy only the shared analysis input. The original samples remain in each output
        // buffer until mixing, so the dry lead doesn't wait for pitch detection or synthesis.
        var inputEnergy: Float = 0
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels {
                guard let value = buffers[channel]?[frame], value.isFinite else { continue }
                sum += value
            }
            let input = sum / Float(channels)
            mono[frame] = input
            inputEnergy += input * input
        }

        let voicing = parameters.voicing
        let chord = parameters.chordMask
        let targetHarmony = parameters.harmony
        let targetTremolo = parameters.tremolo
        let targetRate = parameters.rate
        let conductor = parameters.conductor
        let renderArrangement = conductor.enabled || arrangementRenderer.hasTail
        let targetConductorGain = conductor.outputLevel

        var outputEnergy: Float = 0
        var wetEnergy: Float = 0
        var start = 0
        while start < frames {
            if framesUntilPitchUpdate == 0 {
                if renderArrangement {
                    arrangementRenderer.update(
                        note: shifter.inputNote, enabled: conductor.enabled, tonic: conductor.tonic,
                        minor: conductor.minor, tempo: conductor.tempo
                    )
                }
                if conductor.enabled {
                    if let liveChord = arrangementRenderer.currentChordMask {
                        updateIntervals(.chordTones, chord: liveChord, note: shifter.inputNote)
                    } else {
                        updateIntervals(.diatonicPair(tonic: conductor.tonic, minor: conductor.minor),
                                        chord: nil, note: shifter.inputNote)
                    }
                } else {
                    updateIntervals(voicing, chord: chord, note: shifter.inputNote)
                }
                framesUntilPitchUpdate = pitchUpdateFrames
            }
            let count = min(framesUntilPitchUpdate, frames - start)
            shifter.process(
                input: UnsafePointer(mono.advanced(by: start)),
                upper: upper.advanced(by: start), lower: lower.advanced(by: start),
                count: count, upperInterval: intervals.upper, lowerInterval: intervals.lower
            )
            let paired = intervals.upper != nil && intervals.lower != nil
            let targetUpper = intervals.upper == nil ? 0 : targetHarmony * (paired ? 0.29 : 0.46)
            let targetLower = intervals.lower == nil ? 0 : targetHarmony * (paired ? 0.34 : 0.46)
            for frame in start..<(start + count) {
                upperGain += (targetUpper - upperGain) * controlStep
                lowerGain += (targetLower - lowerGain) * controlStep
                let wet = upper[frame] * upperGain + lower[frame] * lowerGain
                wetHighPass = wet - lastWetInput + highPassPole * wetHighPass
                lastWetInput = wet
                wetLowPass += (wetHighPass - wetLowPass) * lowPassStep
                wetEnergy += wetLowPass * wetLowPass

                tremolo += (targetTremolo - tremolo) * controlStep
                rate += (targetRate - rate) * controlStep
                let tremoloGain: Float = tremolo < 0.000_01
                    ? 1 : 1 - tremolo * Float(0.48 - 0.48 * cos(2 * .pi * tremoloPhase))
                rampOutputGain(conductorLevel: targetConductorGain)
                let band = renderArrangement ? arrangementRenderer.nextSample() : 0
                for channel in 0..<channels {
                    guard let buffer = buffers[channel] else { continue }
                    let dry = buffer[frame].isFinite ? buffer[frame] : 0
                    let mix = (0.85 * dry + wetLowPass) * tremoloGain + band
                    let sample = Self.limit(mix * conductorGain) * monitorGain
                    buffer[frame] = sample
                    outputEnergy += sample * sample
                }
                tremoloPhase += Double(rate) * inverseRate
                if tremoloPhase >= 1 { tremoloPhase -= 1 }
            }
            framesUntilPitchUpdate -= count
            start += count
        }

        let inputNote = shifter.inputNote
        let wetLevel = Self.meter(wetEnergy, count: frames)
        let showHarmony = wetLevel > 0 && targetHarmony > 0.001 && inputNote == selectedNote
        parameters.measure(
            output: Self.meter(outputEnergy, count: frames * channels),
            input: Self.meter(inputEnergy, count: frames), harmony: wetLevel, inputNote: inputNote,
            upper: showHarmony ? pitch(intervals.upper, from: selectedNote) : nil,
            lower: showHarmony ? pitch(intervals.lower, from: selectedNote) : nil
        )
        if conductor.enabled || displayedArrangement {
            let snapshot = conductor.enabled ? arrangementRenderer.snapshot : .idle
            parameters.measureArrangement(snapshot, conductorLevel: conductorGain)
        }
        displayedArrangement = conductor.enabled
    }

    private func rampOutputGain(conductorLevel: Float) {
        let targetMonitorGain = parameters.monitorGain
        if monitorGain < targetMonitorGain {
            monitorGain = min(targetMonitorGain, monitorGain + monitorAttackStep)
        } else {
            monitorGain = max(targetMonitorGain, monitorGain - monitorReleaseStep)
        }
        if conductorGain != conductorLevel {
            conductorGain += (conductorLevel - conductorGain) * conductorStep
            if abs(conductorLevel - conductorGain) < 0.000_1 {
                conductorGain = conductorLevel
            }
        }
    }

    private func updateIntervals(_ voicing: LiveHarmonyVoicing, chord: UInt16?, note: Int?) {
        guard voicing != selectedVoicing || chord != selectedChord || note != selectedNote else { return }
        if selectedVoicing != voicing {
            lastUpperPitch = nil
            lastLowerPitch = nil
        }
        selectedVoicing = voicing
        selectedChord = chord
        selectedNote = note
        guard let note else {
            intervals = LiveHarmonyIntervals(upper: nil, lower: nil)
            return
        }
        intervals = voicing.intervals(forMIDI: note, chordMask: chord,
                                      previousUpper: lastUpperPitch, previousLower: lastLowerPitch)
        if let upperPitch = pitch(intervals.upper, from: note) { lastUpperPitch = upperPitch }
        if let lowerPitch = pitch(intervals.lower, from: note) { lastLowerPitch = lowerPitch }
    }

    private func pitch(_ interval: Float?, from note: Int?) -> Int? {
        guard let interval, let note else { return nil }
        return note + Int(interval.rounded())
    }

    private static func meter(_ energy: Float, count: Int) -> Float {
        let rms = sqrt(energy / Float(count))
        guard rms.isFinite, rms > 0.0006 else { return 0 }
        return min(1, (20 * log10(rms) + 65) / 60)
    }

    private static func limit(_ sample: Float) -> Float {
        let magnitude = abs(sample)
        guard magnitude > 0.82 else { return sample }
        let excess = magnitude - 0.82
        let limited = 0.82 + 0.17 * excess / (excess + 0.17)
        return sample < 0 ? -limited : limited
    }
}
