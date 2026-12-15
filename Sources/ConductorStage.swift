import SwiftUI

private let stageBackground = Color(red: 0.056, green: 0.060, blue: 0.070)
private let stageSurface = Color(red: 0.084, green: 0.087, blue: 0.102)
private let leadTint = Color(red: 0.72, green: 0.98, blue: 0.53)

struct ConductorStage: View {
    @ObservedObject var camera: HandCamera
    let level: Double
    let handPosition: CGPoint?
    let note: Int?
    let arrangement: LiveArrangementSnapshot
    let openCamera: () -> Void
    let closeCamera: () -> Void
    var performanceActive = false
    var handLeadNotes: [Int]? = nil
    var playHandNote: ((Int) -> Void)? = nil

    @State private var phrase: [Int] = []

    private static let pitches = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    private static let phraseCapacity = 18

    var body: some View {
        VStack(spacing: 10) {
            viewfinder
            if let handLeadNotes, !camera.isRunning {
                handPads(handLeadNotes)
            }
            musicReadout
        }
        .onChange(of: note, initial: true) { _, pitch in
            guard let pitch, pitch != phrase.last else { return }
            if phrase.count >= Self.phraseCapacity { phrase.removeFirst() }
            phrase.append(pitch)
        }
        .onChange(of: performanceActive) { _, active in
            if !active { phrase.removeAll(keepingCapacity: true) }
        }
        .onChange(of: handLeadNotes == nil) { _, _ in
            phrase.removeAll(keepingCapacity: true)
        }
    }

    private var viewfinder: some View {
        ZStack(alignment: .top) {
            stageBackground
            if camera.isRunning {
                cameraSurface
                    .padding(.horizontal, 66)
                HStack {
                    Spacer()
                    gainRail
                        .frame(width: 49)
                }
                .padding(.trailing, 12)
                .padding(.vertical, 46)
                .allowsHitTesting(false)
            } else {
                IdleGestureGuide(hasPitchLanes: handLeadNotes != nil)
                    .equatable()
                idlePrompt
            }
            cameraControls
        }
        .frame(minHeight: 215, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(line).allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Performance camera")
        .accessibilityIdentifier("conductor.camera")
    }

    private var cameraSurface: some View {
        GeometryReader { geometry in
            let viewport = fitCamera(in: geometry.size)
            ZStack(alignment: .bottom) {
                CameraPreview(session: camera.session)
                    .accessibilityLabel("Mirrored video")
                if let handLeadNotes {
                    PitchOverlay(notes: handLeadNotes, note: note)
                        .equatable()
                }
                StudioHandLandmarks(hands: camera.conductingHands, frameSize: camera.frameSize)
            }
            .frame(width: viewport.width, height: viewport.height)
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var idlePrompt: some View {
        VStack(spacing: 11) {
            if let message = camera.message {
                Text(message)
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            } else if handLeadNotes != nil {
                HStack(spacing: 21) {
                    Label("Notes", systemImage: "arrow.left.and.right")
                    Label("Volume", systemImage: "arrow.up.and.down")
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(paper)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Move your hand left or right for notes and up or down for volume.")
                Text(camera.isStarting ? "Put one hand in view when the camera starts." :
                        "Play a note below to try the sound.")
                    .font(.system(size: 12))
                    .foregroundStyle(muted)
            } else {
                Label("Hand volume", systemImage: "arrow.up.and.down")
                    .font(.system(size: 14, weight: .medium))
                Text("Raise or lower your hand to mix the performance.")
                    .font(.system(size: 12))
                    .foregroundStyle(muted)
            }
            if !camera.isStarting && (camera.captureStatus.needsAttention || (performanceActive && handLeadNotes == nil)) {
                Button(camera.captureStatus.blocksStart ? "Camera setup" :
                        (camera.captureStatus.problem == nil ? "Turn on camera" : "Retry camera"), action: openCamera)
                    .buttonStyle(StudioButton(small: true))
                    .accessibilityIdentifier("conductor.camera.start")
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(stageBackground, in: RoundedRectangle(cornerRadius: 7))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 37)
    }

    private var cameraControls: some View {
        HStack {
            HStack(spacing: 7) {
                Circle()
                    .fill(handPosition == nil ? muted.opacity(0.65) : leadTint)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(cameraStatus)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(paper)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(stageBackground.opacity(0.90), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityIdentifier("conductor.camera.status")
            Spacer()
            if camera.isRunning && camera.captureStatus.problem == .trackingUnavailable {
                Button("Retry camera", action: openCamera)
                    .buttonStyle(StudioButton(small: true))
                    .accessibilityIdentifier("conductor.camera.retry")
            }
            if camera.isRunning || camera.isStarting {
                Button(camera.isStarting ? "Cancel camera start" : "Camera off", action: closeCamera)
                    .buttonStyle(StudioButton(small: true))
                    .accessibilityIdentifier("conductor.camera.stop")
            }
        }
        .padding(12)
    }

    private var cameraStatus: String {
        if camera.isStarting || camera.captureStatus.needsAttention { return camera.captureStatus.title(for: .camera) }
        if camera.isRunning { return handPosition == nil ? "Show one hand" : "Hand tracked" }
        return "Camera off"
    }

    private func handPads(_ notes: [Int]) -> some View {
        HStack(spacing: 4) {
            ForEach(notes, id: \.self) { pitch in
                Button {
                    playHandNote?(pitch)
                } label: {
                    Text(Self.noteName(pitch))
                }
                .buttonStyle(NotePadStyle(selected: note == pitch))
                .disabled(playHandNote == nil || camera.isStarting)
                .accessibilityLabel("Play \(Self.noteName(pitch))")
                .accessibilityAddTraits(note == pitch ? .isSelected : [])
                .accessibilityIdentifier("conductor.note.\(pitch)")
                .help("Play \(Self.noteName(pitch))")
            }
        }
        .padding(4)
        .background(stageBackground, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(line).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Hand lead notes")
    }

    private var musicReadout: some View {
        HStack(spacing: 13) {
            HStack(spacing: 11) {
                readout(handLeadNotes == nil ? "Voice" : "Lead", value: note.map(Self.noteName),
                        tint: handLeadNotes == nil ? coral : leadTint)
                readout("Chord", value: chordName, tint: leadTint)
                readout("Reply", value: arrangement.replyNote.map(Self.noteName), tint: lavender)
                PhrasePlot(pitches: phrase, capacity: Self.phraseCapacity)
                    .equatable()
                    .frame(width: 78, height: 25)
                    .accessibilityHidden(true)
            }
            Rectangle()
                .fill(line)
                .frame(width: 1, height: 24)
                .accessibilityHidden(true)
            BandMeterStrip(arrangement: arrangement)
                .equatable()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(stageSurface, in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(line).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Current music")
    }

    private func readout(_ title: String, value: String?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .foregroundStyle(muted)
                .font(.system(size: 10, weight: .medium))
            Text(value ?? "—")
                .foregroundStyle(value == nil ? muted : tint)
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
        }
        .frame(width: 41, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "None")
        .accessibilityIdentifier("conductor.readout.\(title.lowercased())")
    }

    private var gainRail: some View {
        let amount = bounded(level)
        let percent = Int((amount * 100).rounded())
        return VStack(spacing: 7) {
            Text("Level")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(muted)
            Canvas { context, size in
                let bar = CGRect(x: size.width * 0.35, y: 0, width: 4, height: size.height)
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(.white.opacity(0.16)))
                let fill = CGRect(x: bar.minX, y: size.height * (1 - amount), width: bar.width,
                                  height: size.height * amount)
                context.fill(Path(roundedRect: fill, cornerRadius: 2), with: .color(leadTint))
                var ticks = Path()
                for step in 0...4 {
                    let y = 1 + (size.height - 2) * Double(step) / 4
                    ticks.move(to: CGPoint(x: bar.maxX + 3, y: y))
                    ticks.addLine(to: CGPoint(x: bar.maxX + 7, y: y))
                }
                context.stroke(ticks, with: .color(.white.opacity(0.28)), lineWidth: 1)
            }
            .frame(width: 25)
            Text("\(percent)%")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(leadTint)
        }
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(stageBackground.opacity(0.94), in: RoundedRectangle(cornerRadius: 5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Performance level")
        .accessibilityValue("\(percent) percent")
        .accessibilityIdentifier("conductor.level")
    }

    private func fitCamera(in bounds: CGSize) -> CGSize {
        let frame = camera.frameSize
        let ratio = frame.width > 0 && frame.height > 0 ? frame.width / frame.height : 4.0 / 3.0
        let width = min(bounds.width, bounds.height * ratio)
        return CGSize(width: width, height: width / ratio)
    }

    private var chordName: String? {
        guard let root = arrangement.chordRoot, Self.pitches.indices.contains(root) else { return nil }
        return Self.pitches[root] + (arrangement.chordMinor ? "m" : "")
    }

    fileprivate static func noteName(_ note: Int) -> String {
        guard (0...127).contains(note) else { return "—" }
        return pitches[note % 12] + String(note / 12 - 1)
    }
}

private struct IdleGestureGuide: View, Equatable {
    let hasPitchLanes: Bool

    var body: some View {
        Canvas { context, size in
            let field = CGRect(origin: .zero, size: size).insetBy(dx: 14, dy: 14)
            guard field.width > 0, field.height > 0 else { return }
            var guides = Path()
            if hasPitchLanes {
                for lane in 1..<HandMelody.laneCount {
                    let x = field.minX + field.width * HandMelody.boundary(before: lane)
                    guides.move(to: CGPoint(x: x, y: field.minY))
                    guides.addLine(to: CGPoint(x: x, y: field.maxY))
                }
            } else {
                guides.move(to: CGPoint(x: field.midX, y: field.minY))
                guides.addLine(to: CGPoint(x: field.midX, y: field.maxY))
            }
            for row in 1...3 {
                let y = field.minY + field.height * Double(row) / 4
                guides.move(to: CGPoint(x: field.minX, y: y))
                guides.addLine(to: CGPoint(x: field.maxX, y: y))
            }
            context.stroke(guides, with: .color(.white.opacity(0.10)), style: StrokeStyle(lineWidth: 1, dash: [2, 5]))
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct PitchOverlay: View, Equatable {
    let notes: [Int]
    let note: Int?

    var body: some View {
        Canvas { context, size in
            if let note, let lane = notes.firstIndex(of: note) {
                let left = HandMelody.boundary(before: lane) * size.width
                let right = HandMelody.boundary(before: lane + 1) * size.width
                context.fill(Path(CGRect(x: left, y: 0, width: right - left, height: size.height)),
                             with: .color(leadTint.opacity(0.20)))
            }
            var dividers = Path()
            for lane in notes.indices.dropFirst() {
                let x = HandMelody.boundary(before: lane) * size.width
                dividers.move(to: CGPoint(x: x, y: 0))
                dividers.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(dividers, with: .color(.black.opacity(0.52)), lineWidth: 3)
            context.stroke(dividers, with: .color(.white.opacity(0.48)), lineWidth: 1)

            for (lane, pitch) in notes.enumerated() {
                let mid = (HandMelody.boundary(before: lane) + HandMelody.boundary(before: lane + 1)) / 2
                let selected = note == pitch
                let point = CGPoint(x: mid * size.width, y: size.height - 15)
                let rect = CGRect(x: point.x - 15, y: point.y - 9, width: 30, height: 18)
                context.fill(Path(roundedRect: rect, cornerRadius: 3),
                             with: .color(selected ? leadTint : stageBackground.opacity(0.89)))
                context.draw(Text(ConductorStage.noteName(pitch))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(selected ? stageBackground : paper), at: point)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct NotePadStyle: ButtonStyle {
    let selected: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let lit = selected || configuration.isPressed
        configuration.label
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(lit ? stageBackground : paper)
            .frame(maxWidth: .infinity)
            .frame(height: 31)
            .background(lit ? leadTint : stageSurface, in: RoundedRectangle(cornerRadius: 4))
            .opacity(isEnabled ? 1 : 0.55)
            .contentShape(Rectangle())
    }
}

private struct PhrasePlot: View, Equatable {
    let pitches: [Int]
    let capacity: Int

    var body: some View {
        Canvas { context, size in
            var grid = Path()
            for fraction in [0.25, 0.50, 0.75] {
                let y = size.height * fraction
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(.white.opacity(0.13)), lineWidth: 1)
            guard let low = pitches.min(), let high = pitches.max() else { return }
            let root = Double(low + high) / 2
            let span = Double(max(6, high - low))
            let stride = (size.width - 4) / Double(capacity - 1)
            var trace = Path()
            for (index, pitch) in pitches.enumerated() {
                let x = 2 + Double(index + capacity - pitches.count) * stride
                let y = size.height / 2 - (Double(pitch) - root) / span * (size.height - 6)
                let point = CGPoint(x: x, y: y)
                if index == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
                if index == pitches.count - 1 {
                    context.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)),
                                 with: .color(leadTint))
                }
            }
            context.stroke(trace, with: .color(leadTint.opacity(0.74)),
                           style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct BandMeterStrip: View, Equatable {
    private let levels: [Int]
    private let details: [Int]

    private static let labels = ["Keys", "Bass", "Drums", "Strings", "Reply"]
    private static let tints = [lavender, mint, coral, Color(red: 0.60, green: 0.77, blue: 1),
                                Color(red: 0.96, green: 0.80, blue: 0.55)]
    private static let segments = 12
    private static let spacing: CGFloat = 13

    init(arrangement: LiveArrangementSnapshot) {
        let values = [arrangement.keysLevel, arrangement.bassLevel, arrangement.beatLevel,
                      arrangement.stringsLevel, arrangement.replyLevel]
        details = values.map { Int((bounded(Double($0)) * 100).rounded()) }
        levels = details.map { percent in
            Int((Double(percent) * Double(Self.segments) / 100).rounded(.up))
        }
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: Self.spacing) {
                ForEach(Self.labels.indices, id: \.self) { index in
                    Text(Self.labels[index])
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(paper)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Self.labels[index])
                        .accessibilityValue("\(details[index]) percent")
                        .accessibilityIdentifier("conductor.band.\(Self.labels[index].lowercased())")
                }
            }
            MeterCanvas(levels: levels)
                .equatable()
                .frame(height: 6)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Band levels")
    }

    private struct MeterCanvas: View, Equatable {
        let levels: [Int]

        var body: some View {
            Canvas { context, size in
                let column = (size.width - Double(levels.count - 1) * spacing) / Double(levels.count)
                let spacingBetweenSegments = 2.0
                let segment = (column + spacingBetweenSegments) / Double(segments)
                guard segment > spacingBetweenSegments else { return }
                var base = Path()
                for (index, value) in levels.enumerated() {
                    let x = Double(index) * (column + spacing)
                    var active = Path()
                    for slot in 0..<segments {
                        let rect = CGRect(x: x + Double(slot) * segment, y: 0,
                                          width: segment - spacingBetweenSegments, height: size.height)
                        if slot < value { active.addRoundedRect(in: rect, cornerSize: CGSize(width: 1, height: 1)) }
                        else { base.addRoundedRect(in: rect, cornerSize: CGSize(width: 1, height: 1)) }
                    }
                    context.fill(active, with: .color(tints[index]))
                }
                context.fill(base, with: .color(.white.opacity(0.12)))
            }
        }
    }
}

private func bounded(_ value: Double) -> Double {
    value.isFinite ? min(1, max(0, value)) : 0
}
