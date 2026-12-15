import SwiftUI

struct SongTimeline: View {
    let song: ProcessedSong
    let position: Double
    let seek: (Double) -> Void

    @State private var drag: Scrub?

    private let axis: CGFloat = 56
    private let chartHeight: CGFloat = 224
    private let tickHeight: CGFloat = 23
    private let chordHeight: CGFloat = 30
    private let waveHeight: CGFloat = 33
    private let ink = Color(red: 0.067, green: 0.054, blue: 0.104)
    private let leadColor = Color(red: 0.713, green: 0.678, blue: 1)
    private let upperColor = Color(red: 1, green: 0.49, blue: 0.715)
    private let lowerColor = Color(red: 0.42, green: 0.91, blue: 0.79)
    private let guideColor = Color(red: 0.75, green: 0.71, blue: 0.83)

    private var duration: Double { max(0.001, song.duration) }
    private var cursor: Double { min(duration, max(0, drag?.time ?? position)) }
    private var playheadWindow: Domain {
        if let drag, drag.track == .detail { return drag.domain }
        let span = min(duration, 16)
        let start = min(max(cursor - span * 0.36, 0), duration - span)
        return Domain(start: start, end: start + span)
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                Canvas { context, size in
                    drawDetail(context, size: size, window: playheadWindow)
                }
                .background(ink)
                .contentShape(Rectangle())
                .gesture(scrub(.detail, width: geometry.size.width, axis: axis))
            }
            .frame(minHeight: chartHeight, maxHeight: .infinity)
            Rectangle().fill(.white.opacity(0.085)).frame(height: 1)
            legend
            if duration > 16 {
                GeometryReader { geometry in
                    Canvas { context, size in drawOverview(context, size: size) }
                        .contentShape(Rectangle())
                        .gesture(scrub(.overview, width: geometry.size.width, axis: 0))
                }
                .frame(height: 28)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
        .background(ink)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.1)).allowsHitTesting(false) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Song timeline, chords and notes")
        .accessibilityValue("\(spokenTime(cursor)) of \(spokenTime(duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: seek(min(duration, position + 5))
            case .decrement: seek(max(0, position - 5))
            @unknown default: break
            }
        }
    }

    private var legend: some View {
        HStack(spacing: 13) {
            legendLabel("Lead", color: leadColor)
            legendLabel("Upper harmony", color: upperColor)
            legendLabel("Lower harmony", color: lowerColor)
            Spacer(minLength: 8)
            if duration > 16 {
                Text("\(clock(playheadWindow.start))–\(clock(playheadWindow.end))  /  \(clock(duration))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(guideColor.opacity(0.84))
            }
        }
        .padding(.horizontal, 13)
        .frame(height: 34)
    }

    private func legendLabel(_ text: String, color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 5)
            Text(text).foregroundStyle(guideColor)
        }
        .font(.system(size: 10, weight: .medium))
    }

    private struct Domain {
        let start: Double
        let end: Double

        var span: Double { end - start }

        func x(_ time: Double, in rect: CGRect) -> CGFloat {
            rect.minX + CGFloat((time - start) / span) * rect.width
        }
    }

    private enum Track { case detail, overview }

    private struct Scrub {
        let track: Track
        let domain: Domain
        var time: Double
    }

    private func scrub(_ track: Track, width: CGFloat, axis: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let domain = track == .detail ? drag?.domain ?? playheadWindow : Domain(start: 0, end: duration)
                let fraction = min(1, max(0, Double((value.location.x - axis) / max(1, width - axis))))
                drag = Scrub(track: track, domain: domain, time: domain.start + domain.span * fraction)
            }
            .onEnded { value in
                let domain = drag?.domain ?? (track == .detail ? playheadWindow : Domain(start: 0, end: duration))
                let fraction = min(1, max(0, Double((value.location.x - axis) / max(1, width - axis))))
                drag = nil
                seek(domain.start + domain.span * fraction)
            }
    }

    private func drawDetail(_ context: GraphicsContext, size: CGSize, window: Domain) {
        guard size.width > axis + 1 else { return }
        let plot = CGRect(x: axis, y: 0, width: size.width - axis, height: size.height)
        let chords = CGRect(x: axis, y: tickHeight, width: plot.width, height: chordHeight)
        let original = CGRect(x: axis, y: chords.maxY, width: plot.width, height: waveHeight)
        let harmony = CGRect(x: axis, y: original.maxY, width: plot.width, height: waveHeight)
        let keys = CGRect(x: 0, y: harmony.maxY, width: axis, height: max(1, size.height - harmony.maxY))
        let roll = CGRect(x: axis, y: keys.minY, width: plot.width, height: keys.height)
        let pitch = pitchRange()

        context.fill(Path(original), with: .color(leadColor.opacity(0.035)))
        context.fill(Path(harmony), with: .color(lowerColor.opacity(0.035)))
        drawPitchGrid(context, keys: keys, roll: roll, pitch: pitch)
        drawTimeGrid(context, plot: plot, window: window)

        var clipped = context
        clipped.clip(to: Path(plot))
        drawChords(clipped, rect: chords, window: window)
        drawWaveform(clipped, data: song.waveform, rect: original.insetBy(dx: 0, dy: 4),
                     window: window, color: leadColor)
        drawWaveform(clipped, data: song.harmonyWaveform, rect: harmony.insetBy(dx: 0, dy: 4),
                     window: window, color: lowerColor)

        var notes = clipped
        notes.clip(to: Path(roll))
        drawNotes(notes, song.melody, time: \.time, midi: \.midi, color: leadColor,
                  rect: roll, pitch: pitch, window: window)
        drawNotes(notes, song.notes, time: \.time, midi: \.upper, color: upperColor,
                  rect: roll, pitch: pitch, window: window)
        drawNotes(notes, song.notes, time: \.time, midi: \.lower, color: lowerColor,
                  rect: roll, pitch: pitch, window: window)

        let separators = [tickHeight, original.minY, harmony.minY, roll.minY]
        for y in separators {
            stroke(context, from: CGPoint(x: 0, y: y + 0.5),
                   to: CGPoint(x: size.width, y: y + 0.5), color: .white.opacity(0.085))
        }
        stroke(context, from: CGPoint(x: axis - 0.5, y: 0),
               to: CGPoint(x: axis - 0.5, y: size.height), color: .white.opacity(0.13))
        axisLabel(context, "CHORD", at: chords.midY)
        axisLabel(context, "SONG", at: original.midY)
        axisLabel(context, "VOICES", at: harmony.midY)

        let x = window.x(cursor, in: plot)
        stroke(clipped, from: CGPoint(x: x, y: 0), to: CGPoint(x: x, y: size.height),
               color: .white.opacity(0.89), width: 1.2)
        context.fill(Path(roundedRect: CGRect(x: x - 4, y: 0, width: 8, height: 5), cornerRadius: 1.5),
                     with: .color(.white))
    }

    private func drawTimeGrid(_ context: GraphicsContext, plot: CGRect, window: Domain) {
        let major = window.span > 8 ? 2.0 : 1.0
        let minor = major / 2
        let first = ceil(window.start / minor) * minor
        for time in stride(from: first, through: window.end, by: minor) {
            let x = window.x(time, in: plot)
            let isMajor = time.truncatingRemainder(dividingBy: major) == 0
            stroke(context, from: CGPoint(x: x, y: isMajor ? 4 : 16),
                   to: CGPoint(x: x, y: plot.maxY), color: .white.opacity(isMajor ? 0.115 : 0.05))
            if isMajor && x + 35 < plot.maxX {
                context.draw(Text(clock(time)).font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(guideColor.opacity(0.83)), at: CGPoint(x: x + 5, y: 11), anchor: .leading)
            }
        }
    }

    private func drawChords(_ context: GraphicsContext, rect: CGRect, window: Domain) {
        let frames = song.chords
        let startIndex = max(0, lowerBound(frames, time: \.time, target: window.start) - 1)
        guard startIndex < frames.count else { return }
        for index in startIndex..<frames.count {
            let frame = frames[index]
            guard frame.time < window.end else { break }
            let end = index + 1 < frames.count ? frames[index + 1].time : duration
            let left = max(rect.minX, window.x(frame.time, in: rect))
            let right = min(rect.maxX, window.x(end, in: rect))
            guard right - left > 2 else { continue }

            let color = frame.chord.map { Color(hue: (Double($0.root) * 0.177 + 0.62).truncatingRemainder(dividingBy: 1),
                                                saturation: 0.39, brightness: 1) } ?? guideColor
            let cell = CGRect(x: left + 1, y: rect.minY + 4, width: right - left - 2, height: rect.height - 8)
            let box = Path(roundedRect: cell, cornerRadius: 5)
            context.fill(box, with: .color(color.opacity(frame.chord == nil ? 0.045 : 0.16)))
            context.stroke(box, with: .color(color.opacity(frame.chord == nil ? 0.12 : 0.45)), lineWidth: 0.7)
            if cell.width >= 17 {
                let label = frame.chord?.name ?? "—"
                let labelBudget = CGFloat(label.count * 6 + 10)
                if cell.width >= labelBudget {
                    context.draw(Text(label).font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(color), at: CGPoint(x: cell.minX + 6, y: cell.midY), anchor: .leading)
                }
            }
        }
    }

    private func drawWaveform(
        _ context: GraphicsContext, data: [Float], rect: CGRect, window: Domain, color: Color
    ) {
        stroke(context, from: CGPoint(x: rect.minX, y: rect.midY),
               to: CGPoint(x: rect.maxX, y: rect.midY), color: color.opacity(0.13))
        guard !data.isEmpty, rect.width > 1 else { return }
        let points = max(2, Int(rect.width / 2))
        var envelope = Path()
        var past = Path()
        for point in 0..<points {
            let position = Double(point) / Double(points - 1)
            let time = window.start + window.span * position
            let encoded = min(Double(data.count - 1), max(0, time / duration * Double(data.count - 1)))
            let bin = Int(encoded)
            let fraction = Float(encoded - Double(bin))
            let peak = data[bin] + (data[min(bin + 1, data.count - 1)] - data[bin]) * fraction
            let height = max(0, min(1, sqrt(CGFloat(max(0, peak))))) * rect.height * 0.475
            let x = rect.minX + CGFloat(position) * rect.width
            let top = CGPoint(x: x, y: rect.midY - height)
            let bottom = CGPoint(x: x, y: rect.midY + height)
            if time <= cursor {
                past.move(to: top)
                past.addLine(to: bottom)
            } else {
                envelope.move(to: top)
                envelope.addLine(to: bottom)
            }
        }
        context.stroke(past, with: .color(color.opacity(0.83)), lineWidth: 1.2)
        context.stroke(envelope, with: .color(color.opacity(0.41)), lineWidth: 1.2)
    }

    private func pitchRange() -> ClosedRange<Int> {
        var notes: [Double] = []
        for index in stride(from: 0, to: song.melody.count, by: max(1, song.melody.count / 96)) {
            if let midi = song.melody[index].midi, midi.isFinite { notes.append(midi) }
        }
        for index in stride(from: 0, to: song.notes.count, by: max(1, song.notes.count / 96)) {
            if let midi = song.notes[index].upper, midi.isFinite { notes.append(midi) }
            if let midi = song.notes[index].lower, midi.isFinite { notes.append(midi) }
        }
        guard let minimum = notes.min(), let maximum = notes.max() else { return 48...76 }
        let bottom = Int(max(0, min(127, minimum.rounded(.down) - 2)))
        let top = Int(max(0, min(127, maximum.rounded(.up) + 2)))
        let middle = (bottom + top) / 2
        return max(0, min(bottom, middle - 9))...min(127, max(top, middle + 9))
    }

    private func drawPitchGrid(_ context: GraphicsContext, keys: CGRect, roll: CGRect, pitch: ClosedRange<Int>) {
        let row = roll.height / CGFloat(pitch.count)
        for midi in pitch.reversed() {
            let top = roll.minY + CGFloat(pitch.upperBound - midi) * row
            let pc = midi % 12
            let raised = [1, 3, 6, 8, 10].contains(pc)
            let key = CGRect(x: raised ? 16 : 1, y: top, width: keys.width - (raised ? 17 : 2), height: row)
            context.fill(Path(key.insetBy(dx: 0, dy: 0.3)), with: .color(.white.opacity(raised ? 0.038 : 0.1)))
            if raised {
                context.fill(Path(CGRect(x: roll.minX, y: top, width: roll.width, height: row)),
                             with: .color(.white.opacity(0.022)))
            }
            if pc == 0 {
                let labelY = min(roll.maxY - 6, max(roll.minY + 6, top + row / 2))
                context.draw(Text("C\(midi / 12 - 1)").font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(guideColor), at: CGPoint(x: 8, y: labelY), anchor: .leading)
                stroke(context, from: CGPoint(x: roll.minX, y: top + row),
                       to: CGPoint(x: roll.maxX, y: top + row), color: leadColor.opacity(0.115))
            }
        }
    }

    private func drawNotes<Frame>(
        _ context: GraphicsContext, _ data: [Frame], time: KeyPath<Frame, Double>,
        midi: KeyPath<Frame, Double?>, color: Color, rect: CGRect, pitch: ClosedRange<Int>, window: Domain
    ) {
        let startIndex = max(0, lowerBound(data, time: time, target: window.start) - 1)
        guard startIndex < data.count else { return }

        var runNote: Int?
        var runStart = data[startIndex][keyPath: time]
        var entered = Path()
        var queued = Path()
        let noteHeight = max(2, min(8, rect.height / CGFloat(pitch.count) * 0.77))

        func emit(_ note: Int, from start: Double, until end: Double) {
            let left = max(rect.minX, window.x(start, in: rect))
            let right = min(rect.maxX, window.x(end, in: rect))
            guard right > left, pitch.contains(note) else { return }
            let center = rect.minY + (CGFloat(pitch.upperBound - note) + 0.5) * rect.height / CGFloat(pitch.count)
            let middle = min(right, max(left, window.x(cursor, in: rect)))
            if middle > left {
                entered.addRoundedRect(in: CGRect(x: left, y: center - noteHeight / 2,
                                                  width: max(1, middle - left), height: noteHeight),
                                       cornerSize: CGSize(width: 2, height: 2))
            }
            if right > middle {
                queued.addRoundedRect(in: CGRect(x: middle, y: center - noteHeight / 2,
                                                 width: max(1, right - middle), height: noteHeight),
                                      cornerSize: CGSize(width: 2, height: 2))
            }
        }

        var last = runStart
        for frame in data[startIndex...] {
            let t = frame[keyPath: time]
            guard t <= window.end else {
                last = window.end
                break
            }
            let value = frame[keyPath: midi]
            let note = value.flatMap { $0.isFinite && (0...127).contains($0) ? Int($0.rounded()) : nil }
            if note != runNote || t - last > 0.15 {
                if let runNote { emit(runNote, from: runStart, until: min(t, last + 0.05)) }
                runStart = t
                runNote = note
            }
            last = t
        }
        if let runNote { emit(runNote, from: runStart, until: min(window.end, last + 0.05)) }
        context.fill(queued, with: .color(color.opacity(0.52)))
        context.fill(entered, with: .color(color))
    }

    private func drawOverview(_ context: GraphicsContext, size: CGSize) {
        guard size.width > 1 else { return }
        let rect = CGRect(origin: .zero, size: size)
        let whole = Domain(start: 0, end: duration)
        let full = Path(roundedRect: rect, cornerRadius: 5)
        context.fill(full, with: .color(.white.opacity(0.04)))
        var contents = context
        contents.clip(to: full)
        drawWaveform(contents, data: song.waveform, rect: rect.insetBy(dx: 0, dy: 4),
                     window: whole, color: leadColor.opacity(0.71))
        let left = whole.x(playheadWindow.start, in: rect)
        let right = whole.x(playheadWindow.end, in: rect)
        let visible = Path(roundedRect: CGRect(x: left, y: 0.5, width: right - left, height: size.height - 1),
                           cornerRadius: 4)
        contents.fill(visible, with: .color(leadColor.opacity(0.15)))
        contents.stroke(visible, with: .color(leadColor.opacity(0.66)), lineWidth: 1)
        let x = whole.x(cursor, in: rect)
        stroke(contents, from: CGPoint(x: x, y: 1), to: CGPoint(x: x, y: size.height - 1),
               color: .white.opacity(0.81))
    }

    private func lowerBound<Frame>(_ data: [Frame], time: KeyPath<Frame, Double>, target: Double) -> Int {
        var first = 0
        var last = data.count
        while first < last {
            let middle = first + (last - first) / 2
            if data[middle][keyPath: time] < target { first = middle + 1 } else { last = middle }
        }
        return first
    }

    private func axisLabel(_ context: GraphicsContext, _ name: String, at y: CGFloat) {
        context.draw(Text(name).font(.system(size: 8, weight: .semibold, design: .monospaced))
            .foregroundStyle(guideColor), at: CGPoint(x: 9, y: y), anchor: .leading)
    }

    private func stroke(_ context: GraphicsContext, from: CGPoint, to: CGPoint,
                        color: Color, width: CGFloat = 1) {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        context.stroke(path, with: .color(color), lineWidth: width)
    }

    private func clock(_ time: Double) -> String {
        let seconds = Int(max(0, time).rounded(.down))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func spokenTime(_ time: Double) -> String {
        let seconds = Int(max(0, time).rounded(.down))
        return "\(seconds / 60) minutes \(seconds % 60) seconds"
    }
}
