import SwiftUI

struct StudioSignalPatch: View {
    let mode: StudioTab
    let inputLabel: String
    let chord: String?
    let harmony: Double
    let tremolo: Double
    let active: Bool
    var outputMuted = false

    private let board = Color(red: 0.054, green: 0.050, blue: 0.078)
    private let module = Color(red: 0.102, green: 0.090, blue: 0.133)
    private let controlGreen = Color(red: 0.748, green: 0.962, blue: 0.468)

    var body: some View {
        GeometryReader { geometry in
            let layout = PatchLayout(width: geometry.size.width)
            ZStack(alignment: .topLeading) {
                board
                wiring(layout)
                switch mode {
                case .live:
                    liveModules(layout)
                case .songs:
                    songModules(layout)
                }
                title
            }
        }
        .frame(height: 106)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(line)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Signal patch")
    }

    private var title: some View {
        HStack(spacing: 6) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 10, weight: .medium))
                .accessibilityHidden(true)
            Text("Signal Patch")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .tracking(0.55)
                .textCase(.uppercase)
                .accessibilityHidden(true)
            Spacer()
            Circle()
                .fill(active ? controlGreen : muted.opacity(0.42))
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text(active ? (mode == .live ? (outputMuted ? "Muted" : "Monitoring") : "Playing") : "Idle")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(active ? controlGreen : muted)
        }
        .foregroundStyle(muted)
        .padding(.horizontal, 13)
        .padding(.top, 9)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func liveModules(_ layout: PatchLayout) -> some View {
        node("Input", detail: inputLabel, icon: "mic", tint: lavender, incoming: false)
            .frame(width: layout.nodeWidth, height: 35)
            .position(x: layout.x(0), y: layout.liveY)
        node("Harmony", detail: chord.map { "\($0) · \(percent(harmony))" } ?? percent(harmony),
             icon: "music.note", tint: coral)
            .frame(width: layout.nodeWidth, height: 35)
            .position(x: layout.x(1), y: layout.liveY)
        node("Tremolo", detail: percent(tremolo), icon: "waveform", tint: controlGreen)
            .frame(width: layout.nodeWidth, height: 35)
            .position(x: layout.x(2), y: layout.liveY)
        node("Output", detail: outputMuted ? "Muted" : "Monitor",
             icon: outputMuted ? "speaker.slash" : "speaker.wave.2", tint: mint, outgoing: false)
            .frame(width: layout.nodeWidth, height: 35)
            .position(x: layout.x(3), y: layout.liveY)
    }

    @ViewBuilder
    private func songModules(_ layout: PatchLayout) -> some View {
        node("Song", detail: inputLabel, icon: "waveform", tint: lavender, incoming: false)
            .frame(width: layout.nodeWidth, height: 35)
            .position(x: layout.x(0), y: layout.songY)
        node("Chord", detail: chord ?? "—", icon: "music.note.list", tint: controlGreen, compact: true)
            .frame(width: layout.nodeWidth, height: 24)
            .position(x: layout.x(1), y: layout.chordY)
        node("Lead", detail: "Melody", icon: "waveform.path", tint: lavender, compact: true)
            .frame(width: layout.nodeWidth, height: 24)
            .position(x: layout.x(1), y: layout.melodyY)
        node("Harmonies", detail: tremolo > 0 ? "\(percent(harmony)) · Tremolo \(percent(tremolo))" : percent(harmony),
             icon: "music.note", tint: coral)
            .frame(width: layout.nodeWidth, height: 35)
            .position(x: layout.x(2), y: layout.songY)
        node("Output", detail: "Song + voices", icon: "speaker.wave.2", tint: mint, outgoing: false)
            .frame(width: layout.nodeWidth, height: 35)
            .position(x: layout.x(3), y: layout.songY)
    }

    private func node(
        _ heading: String,
        detail: String,
        icon: String,
        tint: Color,
        incoming: Bool = true,
        outgoing: Bool = true,
        compact: Bool = false
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: compact ? 9 : 11, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 11)
                .accessibilityHidden(true)
            if compact {
                Text(heading)
                    .foregroundStyle(paper)
                    .lineLimit(1)
                Spacer(minLength: 3)
                Text(detail)
                    .foregroundStyle(tint)
                    .lineLimit(1)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(heading)
                        .foregroundStyle(paper)
                    Text(detail)
                        .foregroundStyle(tint)
                        .truncationMode(.middle)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: compact ? 9 : 10, weight: .semibold, design: .monospaced))
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 5)
                .fill(module)
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(tint.opacity(0.07))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(tint.opacity(active ? 0.48 : 0.26))
                }
        }
        .overlay(alignment: .leading) {
            if incoming { port(tint).offset(x: -2) }
        }
        .overlay(alignment: .trailing) {
            if outgoing { port(tint).offset(x: 2) }
        }
        .accessibilityElement(children: .combine)
    }

    private func port(_ tint: Color) -> some View {
        Circle()
            .fill(tint.opacity(active ? 0.9 : 0.46))
            .frame(width: 5, height: 5)
            .accessibilityHidden(true)
    }

    private func wiring(_ layout: PatchLayout) -> some View {
        Canvas { context, size in
            let step = 13.0
            var grid = Path()
            for x in stride(from: 0.0, through: size.width, by: step) {
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: 0.0, through: size.height, by: step) {
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(.white.opacity(0.07)), lineWidth: 0.5)

            func cable(_ path: Path, tint: Color, intensity: Double) {
                let energized = active ? 0.29 + 0.56 * intensity : 0.27
                if active {
                    context.stroke(path, with: .color(tint.opacity(energized * 0.22)),
                                   style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }
                context.stroke(path, with: .color(tint.opacity(energized)),
                               style: StrokeStyle(lineWidth: 1, lineCap: .round))
            }

            switch mode {
            case .live:
                cable(layout.link(from: 0, y: layout.liveY, to: 1, y: layout.liveY),
                      tint: lavender, intensity: 1)
                cable(layout.link(from: 1, y: layout.liveY, to: 2, y: layout.liveY),
                      tint: coral, intensity: harmony)
                cable(layout.link(from: 2, y: layout.liveY, to: 3, y: layout.liveY),
                      tint: controlGreen, intensity: tremolo)
            case .songs:
                cable(layout.dryLink, tint: mint, intensity: 0.65)
                cable(layout.link(from: 0, y: layout.songY, to: 1, y: layout.chordY),
                      tint: controlGreen, intensity: chord == nil ? 0 : 1)
                cable(layout.link(from: 0, y: layout.songY, to: 1, y: layout.melodyY),
                      tint: lavender, intensity: 1)
                cable(layout.link(from: 1, y: layout.chordY, to: 2, y: layout.songY),
                      tint: controlGreen, intensity: chord == nil ? 0 : 1)
                cable(layout.link(from: 1, y: layout.melodyY, to: 2, y: layout.songY),
                      tint: lavender, intensity: 1)
                cable(layout.link(from: 2, y: layout.songY, to: 3, y: layout.songY),
                      tint: coral, intensity: harmony)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func percent(_ value: Double) -> String {
        let amount = value.isFinite ? min(1, max(0, value)) : 0
        return "\(Int((100 * amount).rounded()))%"
    }
}

private struct PatchLayout {
    let width: CGFloat
    let liveY = 64.0
    let songY = 61.0
    let chordY = 44.0
    let melodyY = 74.0

    private let inset = 14.0
    var nodeWidth: CGFloat { min(161, max(62, (width - 94) / 4)) }

    func x(_ column: Int) -> CGFloat {
        let stride = (width - 2 * inset - nodeWidth) / 3
        return inset + nodeWidth / 2 + CGFloat(column) * stride
    }

    func link(from source: Int, y startY: CGFloat, to destination: Int, y endY: CGFloat) -> Path {
        let start = CGPoint(x: x(source) + nodeWidth / 2, y: startY)
        let end = CGPoint(x: x(destination) - nodeWidth / 2, y: endY)
        let midX = 0.5 * (start.x + end.x)
        return Path { path in
            path.move(to: start)
            path.addCurve(to: end,
                          control1: CGPoint(x: midX, y: start.y),
                          control2: CGPoint(x: midX, y: end.y))
        }
    }

    var dryLink: Path {
        let start = CGPoint(x: x(0) + nodeWidth / 2, y: songY)
        let end = CGPoint(x: x(3) - nodeWidth / 2, y: songY)
        let bottom = 95.0
        let bend = 9.0
        return Path { path in
            path.move(to: start)
            path.addCurve(to: CGPoint(x: start.x + 2 * bend, y: bottom),
                          control1: CGPoint(x: start.x + bend, y: start.y),
                          control2: CGPoint(x: start.x + bend, y: bottom))
            path.addLine(to: CGPoint(x: end.x - 2 * bend, y: bottom))
            path.addCurve(to: end,
                          control1: CGPoint(x: end.x - bend, y: bottom),
                          control2: CGPoint(x: end.x - bend, y: end.y))
        }
    }
}
