import SwiftUI

struct SongStudioView: View {
    @Binding var tab: StudioTab
    @ObservedObject var workspace: SongWorkspace
    var openDemo: (() -> Void)? = nil
    var closeDemo: (() -> Void)? = nil
    @State private var dropTarget = false
    @State private var showsCameraSetup = false
    @StateObject private var camera = HandCamera()

    private var hasHarmonyHand: Bool {
        camera.isRunning && camera.hands.contains { $0.side == .harmony }
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            let chord = workspace.result.flatMap { last($0.chords, at: workspace.position, time: \.time)?.chord }
            StudioSignalPatch(mode: .songs, inputLabel: workspace.title ?? "Song input",
                              chord: chord?.name, harmony: workspace.effectiveHarmony,
                              tremolo: workspace.handTremolo, active: workspace.isPlaying)
            if let song = workspace.result {
                HStack(spacing: 12) {
                    performanceCamera
                        .frame(maxWidth: .infinity)
                    chordMonitor(song, chord: chord)
                        .frame(width: 219)
                    mixMonitor(song)
                        .frame(width: 260)
                }
                .frame(height: 149)
                arrangement(song)
                transport(song)
            } else {
                emptySpace
            }
            if let message = workspace.message {
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(lavender)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(minWidth: 910, minHeight: 810)
        .foregroundStyle(paper)
        .background {
            ZStack {
                plum
                RadialGradient(colors: [lavender.opacity(0.13), .clear], center: .topLeading,
                               startRadius: 0, endRadius: 650)
                RadialGradient(colors: [mint.opacity(0.075), .clear], center: .bottomTrailing,
                               startRadius: 0, endRadius: 560)
            }
            .ignoresSafeArea()
        }
        .dropDestination(for: URL.self) { files, _ in
            guard closeDemo == nil, let file = files.first(where: \.isFileURL) else { return false }
            workspace.load(file)
            return true
        } isTargeted: { dropTarget = $0 }
        .sheet(isPresented: $showsCameraSetup) { SongCameraSetup(camera: camera) }
        .onChange(of: camera.harmony) { _, _ in applyHandMix() }
        .onChange(of: camera.tremolo) { _, _ in applyHandMix() }
        .onChange(of: hasHarmonyHand) { _, _ in applyHandMix() }
        .onChange(of: camera.isRunning) { _, _ in applyHandMix() }
        .onChange(of: workspace.result != nil, initial: true) { _, hasSong in
            if hasSong { camera.refreshSetup() } else { stopHandTracking() }
        }
        .onDisappear(perform: stopHandTracking)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 23, weight: .medium))
                .foregroundStyle(coral)
                .frame(width: 46, height: 46)
                .background(coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(coral.opacity(0.24)) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Gesture Studio")
                    .font(.system(size: 25, weight: .semibold, design: .rounded))
                Text("Song arranger")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(muted)
            }
            Spacer()
            StudioModePicker(tab: $tab)
            Spacer()
            if let closeDemo {
                Button(action: closeDemo) {
                    Label("Back to Songs", systemImage: "chevron.left")
                }
                .buttonStyle(StudioButton())
            } else if workspace.file != nil {
                if let openDemo {
                    Button(action: openDemo) {
                        Label("Play demo", systemImage: "play.fill")
                    }
                    .buttonStyle(StudioButton())
                }
                Button(action: workspace.chooseSong) {
                    Label("Import song", systemImage: "arrow.down.to.line")
                }
                .buttonStyle(StudioButton())
            }
        }
    }

    private var importActions: some View {
        HStack(spacing: 9) {
            Button(action: workspace.chooseSong) {
                Label("Choose audio file", systemImage: "folder")
            }
            .buttonStyle(StudioButton(primary: true))
            if let openDemo {
                Button(action: openDemo) {
                    Label("Play demo", systemImage: "play.fill")
                }
                .buttonStyle(StudioButton())
            }
        }
        .padding(.top, 3)
    }

    private var emptySpace: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 23)
                .fill(panel)
                .overlay {
                    RoundedRectangle(cornerRadius: 23)
                        .strokeBorder(dropTarget ? coral : line, lineWidth: dropTarget ? 2 : 1)
                }
            Canvas { context, size in
                let spacing = max(25, size.width / 30)
                var grid = Path()
                for x in stride(from: spacing, to: size.width, by: spacing) {
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: size.height))
                }
                for y in stride(from: spacing, to: size.height, by: spacing) {
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(lavender.opacity(0.075)), lineWidth: 1)
                let edges: [(Color, CGFloat, CGFloat)] = [(coral, 0.21, 0.50), (mint, 0.55, 0.82),
                                                          (lavender, 0.34, 0.68)]
                for (color, first, second) in edges {
                    let width = size.width * 0.24
                    let height = size.height * 0.055
                    let leading = CGRect(x: size.width * first - width * 0.5, y: size.height * 0.18,
                                         width: width, height: height)
                    let trailing = CGRect(x: size.width * second - width * 0.5, y: size.height * 0.77,
                                          width: width, height: height)
                    for rect in [leading, trailing] {
                        context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(color.opacity(0.07)))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 23))
            .accessibilityHidden(true)
            VStack(spacing: 14) {
                if let step = workspace.step {
                    ProgressView()
                        .controlSize(.large)
                    Text(step.rawValue)
                        .font(.system(size: 27, weight: .semibold, design: .rounded))
                    Text(workspace.title ?? "")
                        .foregroundStyle(muted)
                        .lineLimit(1)
                    Button("Cancel") { workspace.cancel() }
                        .buttonStyle(StudioButton())
                } else {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(lavender)
                        .frame(width: 61, height: 61)
                        .background(lavender.opacity(0.11), in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityHidden(true)
                    Text(workspace.isDemo ? StudioDemo.title
                         : (workspace.file == nil ? "Drop a song here" : "Build chord-following harmonies"))
                        .font(.system(size: 31, weight: .semibold, design: .rounded))
                    if workspace.isDemo {
                        Button {
                            workspace.playDemo()
                        } label: {
                            Label("Play demo", systemImage: "play.fill")
                        }
                        .buttonStyle(StudioButton(primary: true))
                    } else if let file = workspace.file {
                        Text(file.lastPathComponent)
                            .font(.system(size: 14))
                            .foregroundStyle(muted)
                            .lineLimit(1)
                        HStack(spacing: 9) {
                            if workspace.vocalStem != nil {
                                Button("Try without vocal stem") { workspace.clearStem() }
                                    .buttonStyle(StudioButton())
                            }
                            Button("Build harmonies") { workspace.rebuild() }
                                .buttonStyle(StudioButton(primary: true))
                        }
                    } else {
                        Text("See the chords and hear two harmony lines follow the melody.")
                            .font(.system(size: 14))
                            .foregroundStyle(muted)
                        importActions
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 570)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func arrangement(_ song: ProcessedSong) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(workspace.title ?? song.name)
                    .font(.system(size: 23, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .help(workspace.title ?? song.name)
                Text("Chord and note timeline")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(muted)
            }
            SongTimeline(song: song, position: workspace.position, seek: workspace.seek)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(13)
        .background(panel, in: RoundedRectangle(cornerRadius: 19))
        .overlay { RoundedRectangle(cornerRadius: 19).strokeBorder(line).allowsHitTesting(false) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var performanceCamera: some View {
        HStack(spacing: 12) {
            GeometryReader { geometry in
                ZStack(alignment: .bottom) {
                    ZStack {
                        if camera.isRunning {
                            CameraPreview(session: camera.session)
                            StudioHandLandmarks(hands: camera.hands, frameSize: camera.frameSize)
                        } else {
                            Color(red: 0.045, green: 0.043, blue: 0.069)
                            Image(systemName: "hand.raised.fingers.spread")
                                .font(.system(size: 35, weight: .ultraLight))
                                .foregroundStyle(mint.opacity(0.62))
                                .accessibilityHidden(true)
                            RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(mint.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                                .padding(12)
                                .accessibilityHidden(true)
                        }
                    }
                    if camera.isRunning {
                        HStack {
                            Text("Harmony")
                            Spacer()
                            Text("Tremolo")
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .padding(5)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.60))
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            .frame(minWidth: 142, maxWidth: 255, maxHeight: .infinity)
            .accessibilityLabel(camera.isRunning ? "Mirrored hand tracking camera" : "Camera off")
            VStack(alignment: .leading, spacing: 6) {
                Text("Hand control")
                    .font(.system(size: 13, weight: .semibold))
                if camera.isStarting {
                    ProgressView(camera.captureStatus.title(for: .camera)).controlSize(.small)
                } else if camera.isRunning {
                    Text(camera.message ?? "Open left for harmony. Pinch right for tremolo.")
                        .font(.system(size: 10))
                        .foregroundStyle(muted)
                        .fixedSize(horizontal: false, vertical: true)
                    gestureMeter("Harmony", value: workspace.effectiveHarmony, tint: coral)
                    gestureMeter("Tremolo", value: workspace.handTremolo, tint: mint)
                } else {
                    Text(camera.message ?? "Spread left thumb and index for harmony. Pinch right for tremolo.")
                        .font(.system(size: 11))
                        .foregroundStyle(muted)
                        .lineLimit(4)
                }
                Button(action: toggleSongCamera) {
                    Label(songCameraAction,
                          systemImage: camera.isRunning ? "video.slash" : "video")
                }
                .buttonStyle(StudioButton(small: true))
                .accessibilityIdentifier("studio.songs.camera")
            }
            .frame(minWidth: 106, maxWidth: .infinity, alignment: .leading)
        }
        .padding(9)
        .background(panel, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(line).allowsHitTesting(false) }
    }

    private func gestureMeter(_ title: String, value: Double, tint: Color) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .frame(width: 42, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(tint.opacity(0.14))
                    Capsule().fill(tint).frame(width: geometry.size.width * value)
                }
            }
            .frame(height: 4)
        }
        .foregroundStyle(tint)
        .accessibilityLabel("\(title), \(Int((value * 100).rounded())) percent")
    }

    private func applyHandMix() {
        workspace.updateHands(harmony: hasHarmonyHand ? Double(camera.harmony) : nil,
                              tremolo: camera.isRunning ? Double(camera.tremolo) : 0)
    }

    private var songCameraAction: String {
        if camera.isStarting { return "Cancel camera start" }
        if camera.captureStatus.needsAttention { return "Camera setup" }
        return camera.isRunning ? "Turn off camera" : "Turn on camera"
    }

    private func toggleSongCamera() {
        if camera.isStarting { camera.stop() }
        else if camera.captureStatus.needsAttention {
            camera.refreshSetup()
            showsCameraSetup = true
        } else if camera.isRunning { camera.stop() }
        else { camera.start() }
    }

    private func stopHandTracking() {
        camera.stop()
        workspace.updateHands(harmony: nil, tremolo: 0)
    }

    private func chordMonitor(_ song: ProcessedSong, chord: SongChord?) -> some View {
        let melody = last(song.melody, at: workspace.position, time: \.time)?.midi
        let voices = last(song.notes, at: workspace.position, time: \.time)
        return VStack(alignment: .leading, spacing: 7) {
            Label("Detected chord", systemImage: "music.note.list")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(lavender)
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(chord?.name ?? "—")
                    .font(.system(size: 31, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .accessibilityLabel(chord?.name ?? "No detected chord")
                if let chord {
                    Text(chord.pitchClasses.map { pitchNames[$0] }.joined(separator: " · "))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            HStack(spacing: 5) {
                note("Lead", pitch: melody, tint: lavender)
                note("Upper", pitch: voices?.upper, tint: coral)
                note("Lower", pitch: voices?.lower, tint: mint)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(line).allowsHitTesting(false) }
    }

    private func mixMonitor(_ song: ProcessedSong) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Mix and voices").font(.system(size: 13, weight: .semibold))
            fader("Song", value: $workspace.originalGain, tint: lavender)
            fader("Harmonies", value: $workspace.harmonyGain, tint: mint)
                .disabled(workspace.harmoniesMuted)
            if workspace.isDemo {
                Toggle("Mute harmonies", isOn: $workspace.harmoniesMuted)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11, weight: .medium))
                    .help("Compare the original demo with the generated harmonies.")
            } else {
                HStack(spacing: 7) {
                    Text(song.usesVocalStem ? "Vocal stem" : "Generated voices")
                        .font(.system(size: 10))
                        .foregroundStyle(muted)
                    Spacer()
                    Menu {
                        Button(song.usesVocalStem ? "Replace vocal stem" : "Add aligned vocal stem") {
                            workspace.chooseStem()
                        }
                        if song.usesVocalStem { Button("Remove vocal stem") { workspace.clearStem() } }
                    } label: {
                        Label("Voice source", systemImage: "person.wave.2")
                            .font(.system(size: 11))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Use an isolated vocal file that starts at the same time as the song.")
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(line).allowsHitTesting(false) }
    }

    private func note(_ title: String, pitch: Double?, tint: Color) -> some View {
        VStack(spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(muted)
            Text(noteName(pitch))
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(tint.opacity(0.085), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func fader(_ title: String, value: Binding<Double>, tint: Color) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .monospacedDigit()
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(muted)
            Slider(value: value, in: 0...1)
                .tint(tint)
                .accessibilityLabel(title + " volume")
        }
    }

    private func transport(_ song: ProcessedSong) -> some View {
        HStack(spacing: 12) {
            Button {
                workspace.seek(to: 0)
            } label: {
                Image(systemName: "backward.end.fill")
            }
            .accessibilityLabel("Go to start")
            .buttonStyle(StudioButton(small: true))
            Button {
                workspace.togglePlayback()
            } label: {
                Label(workspace.isPlaying ? "Pause" : "Play", systemImage: workspace.isPlaying ? "pause.fill" : "play.fill")
            }
            .buttonStyle(StudioButton(primary: true, small: true))
            Text(playbackTime(workspace.position) + "  /  " + playbackTime(song.duration))
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(muted)
                .accessibilityLabel(playbackTime(workspace.position) + " of " + playbackTime(song.duration))
            Spacer()
            if workspace.isExporting { ProgressView().controlSize(.small) }
            Menu {
                Button("Mix WAV") { workspace.chooseExport(harmonyOnly: false) }
                Button("Harmony track WAV") { workspace.chooseExport(harmonyOnly: true) }
                    .disabled(!song.hasHarmony)
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(workspace.isExporting)
            .help("Export the chord-following arrangement with the mix sliders.")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(panel, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(line).allowsHitTesting(false) }
    }

    private func playbackTime(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    private func noteName(_ pitch: Double?) -> String {
        guard let pitch, (0...127).contains(pitch) else { return "—" }
        let midi = Int(pitch.rounded())
        return pitchNames[midi % 12] + String(midi / 12 - 1)
    }

    private let pitchNames = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    private func last<Frame>(_ frames: [Frame], at position: Double, time: KeyPath<Frame, Double>) -> Frame? {
        var low = 0
        var high = frames.count
        while low < high {
            let middle = low + (high - low) / 2
            if frames[middle][keyPath: time] <= position { low = middle + 1 }
            else { high = middle }
        }
        return low > 0 ? frames[low - 1] : nil
    }
}
