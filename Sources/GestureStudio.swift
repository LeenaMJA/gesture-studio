import AVFoundation
import SwiftUI
import Vision

#if !GESTURE_STUDIO_TESTS
@main
#endif
struct GestureStudioApp: App {
    var body: some Scene {
        WindowGroup(windowTitle) {
            StudioWorkspace()
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1136, height: 850)
        .windowResizability(.contentMinSize)
    }

    private var windowTitle: String {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            return "Gesture Studio \(version)"
        }
        return "Gesture Studio"
    }
}

let plum = Color(red: 0.062, green: 0.053, blue: 0.095)
let panel = Color(red: 0.100, green: 0.084, blue: 0.146)
let paper = Color(red: 0.973, green: 0.949, blue: 0.985)
let muted = Color(red: 0.710, green: 0.674, blue: 0.767)
let coral = Color(red: 1.000, green: 0.570, blue: 0.721)
let mint = Color(red: 0.504, green: 0.916, blue: 0.783)
let lavender = Color(red: 0.719, green: 0.676, blue: 1.000)
let line = Color.white.opacity(0.11)
private let liveCanvas = Color(red: 0.050, green: 0.048, blue: 0.061)
private let livePanel = Color(red: 0.078, green: 0.075, blue: 0.092)
private let liveLime = Color(red: 0.58, green: 1, blue: 0.29)

enum StudioTab: String, CaseIterable {
    case live = "Live"
    case songs = "Songs"

    var icon: String {
        switch self {
        case .live: "hand.raised"
        case .songs: "waveform"
        }
    }
}

struct StudioWorkspace: View {
    @State private var tab = StudioTab.live
    @State private var showingDemo = false
    @StateObject private var songs = SongWorkspace()
    @StateObject private var demo = SongWorkspace()

    var body: some View {
        switch tab {
        case .live:
            StudioView(tab: $tab, backing: showingDemo ? demo : songs)
        case .songs:
            if showingDemo {
                SongStudioView(tab: $tab, workspace: demo, closeDemo: {
                    demo.pause()
                    showingDemo = false
                })
                .onDisappear { demo.pause() }
            } else {
                SongStudioView(tab: $tab, workspace: songs, openDemo: {
                    songs.pause()
                    showingDemo = true
                    demo.playDemo()
                })
                .onDisappear { songs.pause() }
            }
        }
    }
}

struct StudioModePicker: View {
    @Binding var tab: StudioTab

    var body: some View {
        HStack(spacing: 3) {
            ForEach(StudioTab.allCases, id: \.self) { choice in
                Button {
                    tab = choice
                } label: {
                    Label(choice.rawValue, systemImage: choice.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 82)
                        .padding(.vertical, 7)
                        .foregroundStyle(tab == choice ? paper : muted)
                        .background {
                            if tab == choice {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(.white.opacity(0.09))
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(tab == choice ? .isSelected : [])
                .accessibilityIdentifier("studio.tab.\(choice.rawValue.lowercased())")
            }
        }
        .padding(4)
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(line) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Studio mode")
    }
}

struct StudioView: View {
    @Binding var tab: StudioTab
    @ObservedObject var backing: SongWorkspace
    @StateObject private var audio = VocalAudio()
    @StateObject private var camera = HandCamera()
    @State private var mode: Mode = .conduct
    @State private var manualHarmony = 0.50
    @State private var manualTremolo = 0.0
    @State private var rate = 5.0
    @State private var leadOnly = false
    @State private var monitorLevel = 0.40
    @State private var voice: Voice = .third
    @State private var tonic = 0
    @State private var minor = false
    @State private var demoTonic = 2
    @State private var demoMinor = false
    @State private var conductingHand = ConductingHand()
    @State private var leadInput: LeadInput = .voice
    @State private var handMelody = HandMelody()
    @State private var handRelease: Task<Void, Never>?
    @State private var handPreview: Task<Void, Never>?
    @State private var previewNote: Int?
    @State private var tempo = 86.0
    @State private var pendingPerformanceCamera = false
    @State private var showsPerformanceSettings = false
    @State private var showsCaptureSetup = false

    private enum Mode: String, CaseIterable {
        case conduct = "Conduct"
        case manual = "Manual"
        case hands = "Hand FX"
    }

    private enum LeadInput: String, CaseIterable {
        case voice = "Voice"
        case hand = "Hand"
    }

    private struct ConductorSettings: Equatable {
        let enabled: Bool
        let tonic: Int
        let minor: Bool
        let tempo: Float
    }

    private enum Voice: String, CaseIterable {
        case fifth = "Upper fifth"
        case third = "Lower third"
        case pair = "Two thirds"
        case chords = "Song chords"
    }

    private let keyNames = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    private var handControlActive: Bool {
        mode == .hands && camera.isRunning
    }

    private var harmony: Double {
        if leadOnly { return 0 }
        return handControlActive ? Double(camera.harmony) : manualHarmony
    }

    private var tremolo: Double {
        if leadOnly || mode == .conduct { return 0 }
        return handControlActive ? Double(camera.tremolo) : manualTremolo
    }

    private var voicing: LiveHarmonyVoicing {
        let isDemo = audio.source == .demo
        let key = isDemo ? demoTonic : tonic
        let isMinor = isDemo ? demoMinor : minor
        switch voice {
        case .fifth: return .fifth
        case .third: return .diatonicThird(tonic: key, minor: isMinor)
        case .pair: return .diatonicPair(tonic: key, minor: isMinor)
        case .chords: return .chordTones
        }
    }

    private var conductorSettings: ConductorSettings {
        let demo = audio.source == .demo
        return ConductorSettings(enabled: mode == .conduct && !leadOnly,
                                 tonic: demo ? demoTonic : tonic, minor: demo ? demoMinor : minor,
                                 tempo: Float(tempo))
    }

    private var performanceLevel: Double {
        let mixed = audio.source == .hand || (audio.source != .idle && conductorSettings.enabled)
        return mixed ? Double(audio.conductorLevel) : conductingHand.level
    }

    private var handLeadSelected: Bool {
        mode == .conduct && leadInput == .hand
    }

    private var handLeadNotes: [Int]? {
        guard handLeadSelected, audio.source != .demo else { return nil }
        return HandMelody.notes(tonic: tonic, minor: minor)
    }

    private var stageNote: Int? {
        if audio.source == .hand && camera.isRunning { return handMelody.note(tonic: tonic, minor: minor) }
        return audio.inputNote
    }

    private var livePerformanceActive: Bool {
        if handLeadSelected { return audio.source == .hand && (camera.isRunning || camera.isStarting) }
        return audio.source == .mic || audio.microphoneStatus.phase == .reconnecting
    }

    private var microphoneIsStarting: Bool {
        switch audio.microphoneStatus.phase {
        case .requestingPermission, .starting, .reconnecting: true
        case .idle, .running: false
        }
    }

    private var activeChord: SongChord? {
        backing.isPlaying && voice == .chords ? backing.currentChord : nil
    }

    private var activeChordMask: UInt16? {
        activeChord?.pitchClasses.reduce(into: UInt16(0)) { mask, note in
            mask |= UInt16(1) << note
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            if mode != .conduct {
                StudioSignalPatch(mode: .live, inputLabel: audioStatus, chord: activeChord?.name,
                                  harmony: harmony, tremolo: tremolo, active: audio.source != .idle,
                                  outputMuted: audio.isMonitorMuted)
            }
            modeBar
            if mode == .conduct {
                ConductorStage(camera: camera, level: performanceLevel, handPosition: conductingHand.position,
                               note: stageNote, arrangement: audio.arrangement,
                               openCamera: openPerformanceCamera, closeCamera: closePerformanceCamera,
                               performanceActive: audio.source != .idle,
                               handLeadNotes: handLeadNotes, playHandNote: previewHandNote)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                conductorFooter
            } else {
                stage.frame(maxWidth: .infinity, maxHeight: .infinity)
                controls
                audioBar
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(minWidth: 910, minHeight: 660)
        .foregroundStyle(paper)
        .background(liveCanvas.ignoresSafeArea())
        .sheet(isPresented: $showsCaptureSetup) {
            LiveCaptureSetup(camera: camera, audio: audio, cameraAction: performCameraSetupAction,
                             microphoneAction: performMicrophoneSetupAction, refresh: refreshCaptureSetup)
        }
        .onAppear(perform: audio.refreshMicrophoneStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            audio.refreshMicrophoneStatus()
        }
        .onChange(of: harmony, initial: true) { _, _ in updateEffects() }
        .onChange(of: tremolo) { _, _ in updateEffects() }
        .onChange(of: rate) { _, _ in updateEffects() }
        .onChange(of: monitorLevel, initial: true) { _, level in audio.setMonitorLevel(Float(level)) }
        .onChange(of: voicing, initial: true) { _, setting in audio.setVoicing(setting) }
        .onChange(of: activeChordMask, initial: true) { _, mask in audio.setChord(pitchMask: mask) }
        .onChange(of: conductorSettings, initial: true) { _, setting in
            applyConductor(setting)
            if audio.source == .hand { sendHandNote() }
        }
        .onChange(of: mode, initial: true) { _, selection in
            camera.setConducting(selection == .conduct)
            if selection != .conduct { pendingPerformanceCamera = false }
        }
        .onReceive(camera.conductingUpdates) { hands in
            guard mode == .conduct, camera.isRunning else { return }
            let priorLevel = conductingHand.level
            conductingHand.update(hands, allowWideMove: handLeadSelected && hands.count == 1)
            if conductingHand.level != priorLevel { applyConductor(conductorSettings) }
            if handLeadSelected && (audio.source == .hand || audio.isStarting) {
                updateHandMelody(conductingHand.position)
            }
        }
        .onChange(of: audio.isStarting) { _, isStarting in
            guard !isStarting else { return }
            finishPerformanceStartup()
            if previewNote != nil {
                if audio.source == .hand { finishPreviewAfterNote() } else { clearHandLead() }
            }
        }
        .onChange(of: audio.source) { _, source in
            if source == .mic && handLeadSelected {
                clearHandLead()
                leadInput = .voice
            }
        }
        .onChange(of: camera.isRunning) { _, running in
            if !running {
                conductingHand.clearTracking()
                if audio.source == .hand || audio.isStarting { clearHandLead() }
            }
        }
        .onDisappear {
            pendingPerformanceCamera = false
            clearHandLead()
            audio.stop()
            camera.stop()
            backing.pause()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(coral)
                    .accessibilityHidden(true)
                Text("Gesture Studio")
                    .font(.system(size: 23, weight: .semibold))
            }
            Spacer()
            StudioModePicker(tab: $tab)
            Spacer()
            Button(action: presentCaptureSetup) {
                Label("Device setup", systemImage: captureSetupNeedsAttention ? "exclamationmark.circle" : "gearshape")
            }
            .buttonStyle(StudioButton(small: true))
            .accessibilityHint("Check camera and microphone permission and device status")
            .accessibilityIdentifier("studio.live.deviceSetup")
            if mode == .conduct {
                Button(action: toggleDemo) {
                    Label(audio.source == .demo ? "Stop demo" : "Demo",
                          systemImage: audio.source == .demo ? "stop.fill" : "play.fill")
                }
                .buttonStyle(StudioButton())
                .disabled(audio.isStarting)
                .accessibilityIdentifier("studio.live.demo")
                Button(action: togglePerformance) {
                    Label(pendingPerformanceCamera ? "Cancel" : (livePerformanceActive ? "Stop" : "Start performance"),
                          systemImage: livePerformanceActive || pendingPerformanceCamera ? "stop.fill" :
                              (handLeadSelected ? "hand.raised" : "mic"))
                }
                .buttonStyle(StudioButton(primary: !livePerformanceActive && !pendingPerformanceCamera))
                .accessibilityIdentifier("studio.live.performance")
                .help(handLeadSelected ? "Start the camera and play the melody with one hand."
                      : "Start your microphone and hand-tracking camera together.")
            } else {
                if audio.isStarting {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Starting audio")
                }
                Button {
                    if microphoneIsStarting || audio.source == .mic { stopMicrophone() }
                    else if audio.microphoneStatus.blocksStart { presentCaptureSetup() }
                    else { startMicrophone() }
                } label: {
                    Label(microphoneIsStarting ? "Cancel microphone setup" :
                            (audio.source == .mic ? "Stop microphone" : "Start microphone"),
                          systemImage: microphoneIsStarting || audio.source == .mic ? "stop.fill" : "mic")
                }
                .buttonStyle(StudioButton(primary: audio.source != .mic && !microphoneIsStarting))
                .disabled(audio.isStarting && !microphoneIsStarting)
            }
        }
    }

    private var captureSetupNeedsAttention: Bool {
        camera.captureStatus.needsAttention || (!handLeadSelected && audio.microphoneStatus.needsAttention)
    }

    private var modeBar: some View {
        HStack(spacing: 12) {
            if mode == .conduct {
                Text("Lead")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(muted)
                Picker("Melody lead", selection: Binding(get: { leadInput }, set: selectLeadInput)) {
                    ForEach(LeadInput.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 142)
                .accessibilityIdentifier("studio.live.lead")
                .help("Choose your voice or one hand to lead the band.")
            }
            Spacer()
            Text("Mode")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(muted)
            Picker("Performance mode", selection: Binding(get: { mode }, set: selectMode)) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 228)
            .accessibilityIdentifier("studio.live.mode")
        }
        .padding(.top, 9)
        .background(alignment: .top) { Rectangle().fill(line).frame(height: 1) }
    }

    private var conductorFooter: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                if audio.source != .idle {
                    Button {
                        audio.setMonitorMuted(!audio.isMonitorMuted)
                    } label: {
                        Label(audio.isMonitorMuted ? "Unmute monitor" : "Mute monitor",
                              systemImage: audio.isMonitorMuted ? "speaker.wave.2" : "speaker.slash")
                    }
                    .buttonStyle(StudioButton(primary: audio.isMonitorMuted, small: true))
                    .accessibilityIdentifier("studio.live.monitor")
                }
                if conductingHand.position == nil {
                    Text("Level")
                        .font(.system(size: 12, weight: .semibold))
                    Slider(value: Binding(get: { conductingHand.level }, set: { level in
                        conductingHand.setManual(level)
                        applyConductor(conductorSettings)
                    }), in: 0...1)
                    .tint(coral)
                    .frame(width: 115)
                    .accessibilityLabel("Manual performance level")
                    .accessibilityValue("\(Int((conductingHand.level * 100).rounded())) percent")
                    .accessibilityIdentifier("studio.live.level")
                    Text("\(Int((conductingHand.level * 100).rounded()))%")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(muted)
                }
                Spacer()
                Button {
                    showsPerformanceSettings.toggle()
                } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(StudioButton(small: true))
                .accessibilityIdentifier("studio.live.settings")
                .popover(isPresented: $showsPerformanceSettings, arrowEdge: .bottom) { performanceSettings }
            }
            if let message = audio.message {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(livePanel, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(line).allowsHitTesting(false) }
    }

    private var performanceSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Performance settings").font(.headline)
            HStack {
                Text("Key")
                Spacer()
                Picker("Arrangement key", selection: audio.source == .demo ? $demoTonic : $tonic) {
                    ForEach(keyNames.indices, id: \.self) { Text(keyNames[$0]).tag($0) }
                }
                .labelsHidden()
                Picker("Arrangement scale", selection: audio.source == .demo ? $demoMinor : $minor) {
                    Text("Major").tag(false)
                    Text("Minor").tag(true)
                }
                .labelsHidden()
            }
            HStack {
                Text("Tempo")
                Slider(value: $tempo, in: 60...132)
                    .accessibilityLabel("Arrangement tempo")
                    .accessibilityValue("\(Int(tempo.rounded())) beats per minute")
                Text("\(Int(tempo.rounded())) bpm")
                    .monospacedDigit()
            }
            if !handLeadSelected {
                HStack {
                    Text("Mic monitor")
                    Slider(value: $monitorLevel, in: 0...1)
                        .accessibilityLabel("Microphone monitor volume")
                        .disabled(audio.source == .demo)
                }
            }
            Toggle("Lead only", isOn: $leadOnly)
        }
        .padding(15)
        .frame(width: 275)
    }

    private var stage: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Camera", systemImage: "video")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if camera.isStarting {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Starting camera")
                }
                if camera.isRunning {
                    Text(camera.captureStatus.problem == .trackingUnavailable ? "Tracking unavailable" :
                            "\(camera.hands.count) \(camera.hands.count == 1 ? "hand" : "hands") tracked")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(muted)
                    if camera.captureStatus.problem == .trackingUnavailable {
                        Button("Retry camera", action: openPerformanceCamera)
                            .buttonStyle(StudioButton(small: true))
                    }
                    Button("Turn off") {
                        mode = .manual
                        camera.stop()
                    }
                        .buttonStyle(StudioButton(primary: false, small: true))
                } else if camera.isStarting {
                    Button("Cancel camera start", action: closePerformanceCamera)
                        .buttonStyle(StudioButton(small: true))
                }
            }
            .frame(height: 23)
            GeometryReader { geometry in
                ZStack {
                    scopeBackdrop
                    if camera.isRunning {
                        let aspect = camera.frameSize.height > 0 ? camera.frameSize.width / camera.frameSize.height : 16.0 / 9.0
                        let width = min(geometry.size.width, geometry.size.height * aspect)
                        ZStack {
                            CameraPreview(session: camera.session)
                                .accessibilityLabel("Mirrored camera preview")
                            StudioHandLandmarks(hands: camera.hands, frameSize: camera.frameSize)
                        }
                        .frame(width: width, height: min(geometry.size.height, width / aspect))
                        .clipped()
                        .overlay {
                            Rectangle().strokeBorder(liveLime.opacity(0.17))
                                .allowsHitTesting(false)
                        }
                    } else {
                        standby
                    }
                    if handControlActive {
                        HStack(spacing: 0) {
                            cue("Harmony", "Left hand", .harmony, coral)
                            Spacer(minLength: 10)
                            cue("Tremolo", "Right hand", .tremolo, mint)
                        }
                        .padding(12)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .allowsHitTesting(false)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(line)
                        .allowsHitTesting(false)
                }
            }
            .frame(minHeight: 148)
        }
        .padding(11)
        .background(livePanel, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(line).allowsHitTesting(false) }
    }

    private var scopeBackdrop: some View {
        Canvas { context, size in
            let step: CGFloat = 22
            var cells = Path()
            for x in stride(from: step, to: size.width, by: step) {
                cells.move(to: CGPoint(x: x, y: 0))
                cells.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: step, to: size.height, by: step) {
                cells.move(to: CGPoint(x: 0, y: y))
                cells.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(cells, with: .color(lavender.opacity(0.08)), lineWidth: 1)
            let middle = size.width / 2
            var guides = Path()
            for x in [middle - size.width * 0.29, middle + size.width * 0.29] {
                let y = size.height * 0.5
                guides.move(to: CGPoint(x: x - 6, y: y))
                guides.addLine(to: CGPoint(x: x + 6, y: y))
                guides.move(to: CGPoint(x: x, y: y - 6))
                guides.addLine(to: CGPoint(x: x, y: y + 6))
            }
            context.stroke(guides, with: .color(liveLime.opacity(0.26)), lineWidth: 1)
        }
        .background {
            RadialGradient(colors: [Color(red: 0.09, green: 0.075, blue: 0.14), liveCanvas],
                           center: .center, startRadius: 0, endRadius: 680)
        }
        .accessibilityHidden(true)
    }

    private var standby: some View {
        VStack(spacing: 7) {
            Image(systemName: "hand.raised.fingers.spread")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(liveLime)
                .accessibilityHidden(true)
            Text(camera.isStarting || camera.captureStatus.needsAttention
                 ? camera.captureStatus.title(for: .camera) : "Camera off")
                .font(.system(size: 17, weight: .semibold))
            Text(camera.message ?? "Live harmony works in Manual. Turn on the camera for hand gestures.")
                .font(.system(size: 12))
                .foregroundStyle(muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 330)
                .fixedSize(horizontal: false, vertical: true)
            if !camera.isStarting {
                Button {
                    if mode != .hands { selectMode(.hands) }
                    else { openPerformanceCamera() }
                } label: {
                    Label(camera.captureStatus.blocksStart ? "Camera setup" : "Turn on camera", systemImage: "video")
                }
                .buttonStyle(StudioButton(primary: true, small: true))
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 24)
    }

    private func cue(_ label: String, _ edge: String, _ side: TrackedHand.Side, _ tint: Color) -> some View {
        let tracking = camera.hands.contains { $0.side == side }
        return HStack(spacing: 6) {
            Circle()
                .fill(tracking ? liveLime : tint.opacity(0.46))
                .frame(width: 5, height: 5)
            Text(label)
                .foregroundStyle(tint)
            Text(edge)
                .foregroundStyle(paper.opacity(0.76))
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(.black.opacity(0.77), in: RoundedRectangle(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(tint.opacity(tracking ? 0.55 : 0.25)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(edge). \(tracking ? "Hand detected" : "Waiting for hand")")
    }

    private var controls: some View {
        VStack(spacing: 7) {
            HStack(spacing: 11) {
                effectModule(
                    "Harmony", icon: "music.note.list",
                    amount: harmony, manual: $manualHarmony, tint: coral,
                    prompt: "Spread thumb and index on the left."
                ) {
                    harmonyDisplay
                } controls: {
                    voiceControls
                }
                effectModule(
                    "Tremolo", icon: "waveform.path",
                    amount: tremolo, manual: $manualTremolo, tint: mint,
                    prompt: "Pinch thumb and index on the right."
                ) {
                    tremoloDisplay
                } controls: {
                    HStack(spacing: 8) {
                        Text("Rate")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(muted)
                        Slider(value: $rate, in: 1...12)
                            .tint(mint)
                            .accessibilityLabel("Tremolo rate")
                            .accessibilityValue(String(format: "%.1f hertz", rate))
                        Text(String(format: "%.1f Hz", rate))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .frame(width: 47, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func effectModule<Display: View, Controls: View>(
        _ title: String, icon: String, amount: Double, manual: Binding<Double>,
        tint: Color, prompt: String,
        @ViewBuilder display: () -> Display, @ViewBuilder controls: () -> Controls
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24, height: 23)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("AMOUNT")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(muted)
                    .accessibilityHidden(true)
                Text("\(Int((amount * 100).rounded()))%")
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
            }
            HStack(spacing: 11) {
                display()
                    .frame(width: 114, height: 35)
                    .background(liveCanvas, in: RoundedRectangle(cornerRadius: 5))
                    .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(line).allowsHitTesting(false) }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if !handControlActive {
                        Slider(value: manual, in: 0...1)
                            .tint(tint)
                            .accessibilityLabel(title + " amount")
                            .accessibilityValue("\(Int((manual.wrappedValue * 100).rounded())) percent")
                    } else {
                        Text(prompt)
                            .font(.system(size: 11))
                            .foregroundStyle(muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    controls()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 39)
        }
        .padding(9)
        .background(livePanel, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(tint.opacity(0.20))
                .allowsHitTesting(false)
        }
    }

    private var harmonyDisplay: some View {
        HStack(spacing: 5) {
            voiceReadout("Lead", notes: [audio.inputNote], blend: Double(audio.inputLevel), tint: lavender)
            let wetNotes = harmony > 0.01 ? [audio.lowerHarmonyNote, audio.upperHarmonyNote] : []
            voiceReadout("Harmony", notes: wetNotes,
                         blend: Double(audio.harmonyLevel), tint: coral)
        }
        .padding(.horizontal, 6)
    }

    private var voiceControls: some View {
        HStack(spacing: 3) {
            Picker("Harmony voice", selection: $voice) {
                ForEach(Voice.allCases.filter { $0 != .chords || backing.result != nil }, id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }
            .frame(width: 110)
            if voice == .third || voice == .pair {
                Picker("Song key", selection: audio.source == .demo ? $demoTonic : $tonic) {
                    ForEach(keyNames.indices, id: \.self) { Text(keyNames[$0]).tag($0) }
                }
                .frame(width: 51)
                Picker("Scale", selection: audio.source == .demo ? $demoMinor : $minor) {
                    Text("Major").tag(false)
                    Text("Minor").tag(true)
                }
                .frame(width: 72)
            } else if voice == .chords, !backing.isPlaying {
                Text("Play backing to follow chords")
                    .font(.system(size: 10))
                    .foregroundStyle(muted)
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
    }

    private func voiceReadout(_ name: String, notes: [Int?], blend: Double, tint: Color) -> some View {
        VStack(spacing: 3) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(tint.opacity(0.16))
                    .frame(height: 11)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(tint.opacity(0.88))
                    .frame(height: 11 * blend)
            }
            let pitches = notes.compactMap { note in
                note.flatMap { (0...127).contains($0) ? keyNames[$0 % 12] + String($0 / 12 - 1) : nil }
            }.joined(separator: " + ")
            Text(pitches.isEmpty ? name : pitches)
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .foregroundStyle(muted)
                .lineLimit(1)
                .minimumScaleFactor(0.74)
        }
        .frame(maxWidth: .infinity)
    }

    private var tremoloDisplay: some View {
        Canvas { context, size in
            var grid = Path()
            for x in stride(from: 9.0, to: size.width - 3, by: 12) {
                grid.move(to: CGPoint(x: x, y: 5))
                grid.addLine(to: CGPoint(x: x, y: size.height - 5))
            }
            grid.move(to: CGPoint(x: 6, y: size.height / 2))
            grid.addLine(to: CGPoint(x: size.width - 6, y: size.height / 2))
            context.stroke(grid, with: .color(mint.opacity(0.12)), lineWidth: 1)
            var wave = Path()
            for step in 0...96 {
                let fraction = Double(step) / 96
                let amplitude = 0.5 - 0.5 * cos(.pi * rate * fraction)
                let point = CGPoint(x: 6 + fraction * (size.width - 12),
                                    y: size.height * (0.32 + amplitude * tremolo * 0.46))
                if step == 0 { wave.move(to: point) } else { wave.addLine(to: point) }
            }
            context.stroke(wave, with: .color(mint.opacity(tremolo > 0.01 ? 0.95 : 0.48)), lineWidth: 1.25)
        }
    }

    private var audioBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Circle()
                    .fill(audio.source == .idle ? muted : mint)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(audioStatus)
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize()
                if audio.source == .mic, let device = audio.inputDeviceName {
                    Text(device)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(muted)
                        .lineLimit(1)
                        .frame(maxWidth: 124, alignment: .leading)
                        .help(device)
                }
                meter("Input", level: audio.inputLevel, tint: lavender)
                meter("Output", level: audio.level, tint: mint)
                Spacer()
                if audio.message == nil {
                    Text("Use headphones to avoid feedback.")
                        .font(.system(size: 12))
                        .foregroundStyle(muted)
                        .lineLimit(2)
                }
                Toggle("Lead only", isOn: $leadOnly)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11, weight: .semibold))
                    .help("Hear your dry voice while keeping your performance settings.")
                Button(action: toggleDemo) {
                    Label(audio.source == .demo ? "Stop demo" : "Vocal demo",
                          systemImage: audio.source == .demo ? "stop.fill" : "play.fill")
                }
                .buttonStyle(StudioButton(primary: false, small: true))
                .disabled(audio.isStarting)
            }
            HStack(spacing: 14) {
                monitorControls
                if mode != .conduct && backing.result != nil {
                    backingControls
                } else {
                    Spacer(minLength: 0)
                }
            }
            if let message = audio.message {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(livePanel, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(line).allowsHitTesting(false) }
    }

    private var monitorControls: some View {
        HStack(spacing: 7) {
            Button {
                audio.setMonitorMuted(!audio.isMonitorMuted)
            } label: {
                Label(audio.isMonitorMuted ? "Unmute monitor" : "Mute monitor",
                      systemImage: audio.isMonitorMuted ? "speaker.wave.2" : "speaker.slash")
            }
            .buttonStyle(StudioButton(primary: audio.isMonitorMuted, small: true))
            .disabled(audio.source == .idle)
            .help("Mute the live microphone and harmony output while keeping the input meter active.")
            Text("Mic monitor volume")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(muted)
            Slider(value: $monitorLevel, in: 0...1)
                .tint(lavender)
                .controlSize(.small)
                .frame(width: 86)
                .disabled(audio.source == .demo)
                .accessibilityLabel("Mic monitor volume")
                .accessibilityValue("\(Int((monitorLevel * 100).rounded())) percent")
            Text("\(Int((monitorLevel * 100).rounded()))%")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(muted)
                .frame(width: 27, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private var backingControls: some View {
        HStack(spacing: 8) {
            Button {
                if backing.isPlaying {
                    backing.pause()
                } else {
                    if audio.source == .demo { audio.stop() }
                    voice = .chords
                    backing.playBacking()
                }
            } label: {
                Label(backing.isPlaying ? "Pause backing" : "Play backing",
                      systemImage: backing.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(StudioButton(small: true))
            if let title = backing.title {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private var audioStatus: String {
        switch audio.source {
        case .idle: "Audio off"
        case .mic: audio.isMonitorMuted ? "Mic live · muted" : "Mic live"
        case .demo: audio.isMonitorMuted ? "Demo · muted" : "Demo playing"
        case .hand: audio.isMonitorMuted ? "Hand lead · muted" : "Hand lead live"
        }
    }

    private func meter(_ label: String, level: Float, tint: Color) -> some View {
        HStack(spacing: 2) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(muted)
                .padding(.trailing, 3)
            ForEach(0..<10) { index in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill((index > 8 ? coral : tint).opacity(level > Float(index) / 10 ? 1 : 0.15))
                    .frame(width: 3, height: 10)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label + " level")
        .accessibilityValue("\(Int((level * 100).rounded())) percent")
    }

    private func selectMode(_ selected: Mode) {
        guard selected != mode else { return }
        if handLeadSelected {
            clearHandLead()
            if audio.source == .hand || audio.isStarting { audio.stop() }
        }
        mode = selected
        if selected == .conduct {
            backing.pause()
            if camera.isRunning { conductingHand.update(camera.conductingHands) }
        } else {
            conductingHand.clearTracking()
        }
        if selected == .hands && !camera.isRunning { openPerformanceCamera() }
    }

    private func selectLeadInput(_ selected: LeadInput) {
        guard selected != leadInput else { return }
        clearHandLead()
        if audio.source == .mic || audio.source == .hand || audio.isStarting {
            pendingPerformanceCamera = false
            audio.stop()
            camera.stop()
        }
        leadInput = selected
    }

    private func startMicrophone() {
        updateEffects()
        applyConductor(conductorSettings)
        audio.setMonitorLevel(Float(monitorLevel))
        audio.setVoicing(voicing)
        audio.setChord(pitchMask: activeChordMask)
        audio.startMic()
    }

    private func stopMicrophone() {
        pendingPerformanceCamera = false
        audio.stop()
    }

    private func togglePerformance() {
        if livePerformanceActive || pendingPerformanceCamera {
            pendingPerformanceCamera = false
            closePerformanceCamera()
            audio.stop()
        } else if (handLeadSelected ? camera.captureStatus : audio.microphoneStatus).blocksStart {
            presentCaptureSetup()
        } else if handLeadSelected && audio.source == .hand {
            openPerformanceCamera()
        } else {
            pendingPerformanceCamera = true
            if handLeadSelected {
                if audio.source == .demo { audio.stop() }
                applyConductor(conductorSettings)
                audio.startHand()
            } else {
                startMicrophone()
            }
            if !audio.isStarting { finishPerformanceStartup() }
        }
    }

    private func finishPerformanceStartup() {
        guard pendingPerformanceCamera else { return }
        pendingPerformanceCamera = false
        if mode == .conduct && audio.source == (handLeadSelected ? .hand : .mic) {
            openPerformanceCamera()
        }
    }

    private func toggleDemo() {
        clearHandLead()
        if audio.source == .demo {
            audio.stop()
        } else {
            backing.pause()
            if voice == .chords { voice = .pair }
            updateEffects()
            applyConductor(conductorSettings)
            audio.setVoicing(voicing)
            audio.startDemo()
        }
    }

    private func openPerformanceCamera() {
        let status = camera.captureStatus
        if status.blocksStart {
            presentCaptureSetup()
            return
        }
        activateCamera(retry: status.action(for: .camera) == .retry)
    }

    private func activateCamera(retry: Bool) {
        if previewNote != nil { clearHandLead() }
        if retry { camera.retry() } else { camera.start() }
        if camera.isRunning && audio.source == .hand {
            updateHandMelody(conductingHand.position)
            sendHandNote()
        }
    }

    private func closePerformanceCamera() {
        clearHandLead()
        camera.stop()
    }

    private func refreshCaptureSetup() {
        camera.refreshSetup()
        audio.refreshMicrophoneStatus()
    }

    private func presentCaptureSetup() {
        refreshCaptureSetup()
        showsCaptureSetup = true
    }

    private func performCameraSetupAction(_ action: CaptureAction) {
        switch action {
        case .enable, .start: activateCamera(retry: false)
        case .retry: activateCamera(retry: true)
        case .cancel, .stop: closePerformanceCamera()
        case .recheck: camera.refreshSetup()
        case .privacySettings: openCapturePrivacySettings(for: .camera)
        }
    }

    private func performMicrophoneSetupAction(_ action: CaptureAction) {
        switch action {
        case .enable, .start, .retry:
            startMicrophone()
        case .cancel, .stop: stopMicrophone()
        case .recheck: audio.refreshMicrophoneStatus()
        case .privacySettings: openCapturePrivacySettings(for: .microphone)
        }
    }

    private func updateHandMelody(_ position: CGPoint?) {
        guard let position else {
            guard handMelody.lane != nil, handRelease == nil else { return }
            handRelease = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
                handRelease = nil
                handMelody.clear()
                sendHandNote()
            }
            return
        }

        handRelease?.cancel()
        handRelease = nil
        var next = handMelody
        guard next.update(position) != handMelody.lane else { return }
        handMelody = next
        sendHandNote()
    }

    private func previewHandNote(_ note: Int) {
        guard handLeadSelected, !camera.isRunning, !camera.isStarting, !pendingPerformanceCamera,
              audio.source != .demo, !audio.isStarting || previewNote != nil else { return }
        if audio.source == .idle && !audio.isStarting {
            applyConductor(conductorSettings)
            audio.startHand()
        }
        previewNote = note
        sendHandNote()
        if audio.source == .hand { finishPreviewAfterNote() }
    }

    private func finishPreviewAfterNote() {
        handPreview?.cancel()
        handPreview = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(370)) } catch { return }
            handPreview = nil
            previewNote = nil
            sendHandNote()
        }
    }

    private func sendHandNote() {
        audio.setHandNote(previewNote ?? handMelody.note(tonic: tonic, minor: minor))
    }

    private func clearHandLead() {
        handRelease?.cancel()
        handRelease = nil
        handPreview?.cancel()
        handPreview = nil
        previewNote = nil
        handMelody.clear()
        audio.setHandNote(nil)
    }

    private func applyConductor(_ setting: ConductorSettings) {
        audio.setConductor(enabled: setting.enabled, level: Float(conductingHand.level), tonic: setting.tonic,
                           minor: setting.minor, tempo: setting.tempo)
    }

    private func updateEffects() {
        audio.setEffects(harmony: Float(harmony), tremolo: Float(tremolo), rate: Float(rate))
    }
}

struct StudioHandLandmarks: View {
    let hands: [TrackedHand]
    let frameSize: CGSize

    var body: some View {
        Canvas { context, size in
            let tint = liveLime
            for hand in hands {
                let points = hand.joints.mapValues { TrackedHand.project($0, frameSize: frameSize, into: size) }
                var skeleton = Path()
                for (parent, child) in TrackedHand.connections {
                    guard let first = points[parent], let next = points[child] else { continue }
                    skeleton.move(to: first)
                    skeleton.addLine(to: next)
                }
                context.stroke(skeleton, with: .color(.black.opacity(0.65)),
                               style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
                context.stroke(skeleton, with: .color(tint),
                               style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                if let thumb = points[.thumbTip], let index = points[.indexTip] {
                    var span = Path()
                    span.move(to: thumb)
                    span.addLine(to: index)
                    context.stroke(span, with: .color(.white.opacity(0.92)),
                                   style: StrokeStyle(lineWidth: 1.1, lineCap: .round, dash: [3, 4]))
                }
                for point in points.values {
                    let halo = Path(ellipseIn: CGRect(x: point.x - 3.6, y: point.y - 3.6, width: 7.2, height: 7.2))
                    let joint = Path(ellipseIn: CGRect(x: point.x - 2.1, y: point.y - 2.1, width: 4.2, height: 4.2))
                    context.fill(halo, with: .color(tint.opacity(0.52)))
                    context.fill(joint, with: .color(.white))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct StudioButton: ButtonStyle {
    var primary = false
    var small = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: small ? 12 : 13, weight: .semibold))
            .foregroundStyle(primary ? plum : paper)
            .padding(.horizontal, small ? 12 : 15)
            .padding(.vertical, small ? 6 : 9)
            .background(primary ? coral : paper.opacity(0.075), in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(primary ? .clear : line) }
            .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.55)
            .contentShape(RoundedRectangle(cornerRadius: 9))
    }
}
