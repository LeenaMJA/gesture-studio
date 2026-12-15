import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

@MainActor
final class SongWorkspace: ObservableObject {
    @Published private(set) var file: URL?
    @Published private(set) var vocalStem: URL?
    @Published private(set) var result: ProcessedSong?
    @Published private(set) var step: SongProcessingStep?
    @Published private(set) var message: String?
    @Published private(set) var position = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var isExporting = false
    @Published private(set) var isDemo = false
    @Published private(set) var handHarmony: Double?
    @Published private(set) var handTremolo = 0.0
    @Published var originalGain = 0.82 {
        didSet { originalPlayer?.volume = Float(originalGain) }
    }
    @Published var harmonyGain = 0.75 {
        didSet { updateHarmonyVolume() }
    }
    @Published var harmoniesMuted = false {
        didSet { updateHarmonyVolume() }
    }

    var effectiveHarmony: Double { harmoniesMuted ? 0 : harmonyGain * (handHarmony ?? 1) }
    var title: String? { isDemo ? StudioDemo.title : (result?.name ?? file?.lastPathComponent) }
    var currentChord: SongChord? { result?.chords.last(where: { $0.time <= position })?.chord }

    private var job: Task<ProcessedSong, Error>?
    private var jobID = UUID()
    private var autoplayJobID: UUID?
    private var originalPlayer: AVAudioPlayer?
    private var harmonyPlayer: AVAudioPlayer?
    private var timer: Timer?
    private var playbackGraceEndsAt = 0.0
    private var playingBacking = false

    func chooseSong() {
        chooseAudio(title: "Choose a song") { url in self.load(url) }
    }

    func chooseStem() {
        chooseAudio(title: "Choose an aligned vocal stem") { url in
            self.vocalStem = url
            self.rebuild()
        }
    }

    private func chooseAudio(title: String, selected: @escaping @MainActor (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.allowedContentTypes = [.audio]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            selected(url)
        }
    }

    func load(_ url: URL) {
        guard url.isFileURL else { return }
        isDemo = false
        file = url
        vocalStem = nil
        harmoniesMuted = false
        rebuild()
    }

    func playDemo(bundle: Bundle = .main) {
        if isDemo, result != nil {
            pause()
            harmoniesMuted = false
            seek(to: 0)
            play()
            return
        }
        isDemo = true
        guard let song = StudioDemo.song(in: bundle), let lead = StudioDemo.lead(in: bundle) else {
            message = "The demo audio is missing from this copy of Gesture Studio."
            return
        }
        file = song
        vocalStem = lead
        harmoniesMuted = false
        rebuild(autoplay: true)
    }

    func clearStem() {
        vocalStem = nil
        rebuild()
    }

    func cancel() {
        jobID = UUID()
        autoplayJobID = nil
        job?.cancel()
        job = nil
        step = nil
    }

    func rebuild(autoplay: Bool = false) {
        guard let file else { return }
        cancel()
        stop()
        position = 0
        result = nil
        message = nil
        step = .reading
        let id = jobID
        if autoplay { autoplayJobID = id }
        let stem = vocalStem
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            try SongAudio.process(file: file, vocalStem: stem) { stage in
                Task { @MainActor [weak self] in
                    guard let self, self.jobID == id, self.step != nil else { return }
                    self.step = stage
                }
            }
        }
        job = task
        Task {
            defer {
                if jobID == id {
                    job = nil
                    autoplayJobID = nil
                    step = nil
                }
            }
            do {
                let processed = try await task.value
                guard jobID == id else { return }
                result = processed
                if !processed.hasHarmony {
                    message = "No usable chord and melody overlap was found. An aligned vocal stem may help."
                }
                if autoplayJobID == id { play() }
            } catch {
                guard jobID == id else { return }
                message = error.localizedDescription
            }
        }
    }

    func togglePlayback() {
        isPlaying ? pause() : play()
    }

    func updateHands(harmony: Double?, tremolo: Double) {
        if handHarmony != harmony { handHarmony = harmony }
        if handTremolo != tremolo { handTremolo = tremolo }
        updateHarmonyVolume()
    }

    private func harmonyVolume(at time: Double) -> Float {
        let pulse = (1 - cos(2 * .pi * 5 * time)) * 0.48
        return Float(effectiveHarmony * (1 - handTremolo * pulse))
    }

    private func updateHarmonyVolume() {
        harmonyPlayer?.setVolume(harmonyVolume(at: position), fadeDuration: 1.0 / 30)
    }

    func play() {
        startPlayback(backingOnly: false)
    }

    func playBacking() {
        startPlayback(backingOnly: true)
    }

    private func startPlayback(backingOnly: Bool) {
        guard let result, !isPlaying else { return }
        do {
            let backingURL = backingOnly && isDemo ? StudioDemo.backing() : nil
            let original = try AVAudioPlayer(contentsOf: backingURL ?? result.original)
            let harmony = backingOnly ? nil : try AVAudioPlayer(contentsOf: result.harmony)
            if position >= result.duration - 0.02 { position = 0 }
            original.volume = Float(originalGain) * (backingOnly ? 0.64 : 1)
            harmony?.volume = harmonyVolume(at: position)
            original.currentTime = position
            harmony?.currentTime = position
            guard original.prepareToPlay(), harmony?.prepareToPlay() ?? true else {
                throw SongError.problem("Couldn’t prepare song playback.")
            }
            let start = max(original.deviceCurrentTime, harmony?.deviceCurrentTime ?? 0) + 0.12
            guard original.play(atTime: start), harmony?.play(atTime: start) ?? true else {
                original.stop()
                harmony?.stop()
                throw SongError.problem("Couldn’t start song playback. Check your Mac’s sound output.")
            }
            originalPlayer = original
            harmonyPlayer = harmony
            playingBacking = backingOnly
            playbackGraceEndsAt = ProcessInfo.processInfo.systemUptime + 0.25
            isPlaying = true
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.readPlaybackPosition() }
            }
        } catch {
            stop()
            message = error.localizedDescription
        }
    }

    private func readPlaybackPosition() {
        guard let player = originalPlayer, let result else { return }
        if player.isPlaying {
            position = min(result.duration, player.currentTime)
            if handTremolo > 0 { updateHarmonyVolume() }
        } else if ProcessInfo.processInfo.systemUptime >= playbackGraceEndsAt {
            stop()
            position = result.duration
        }
    }

    func pause() {
        autoplayJobID = nil
        guard isPlaying else { return }
        position = originalPlayer?.currentTime ?? position
        stop()
    }

    func seek(to time: Double) {
        guard time.isFinite, let result else { return }
        let resume = isPlaying
        let backingOnly = playingBacking
        stop()
        position = min(result.duration, max(0, time))
        if resume && position < result.duration - 0.02 { startPlayback(backingOnly: backingOnly) }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        originalPlayer?.stop()
        harmonyPlayer?.stop()
        originalPlayer = nil
        harmonyPlayer = nil
        playingBacking = false
        isPlaying = false
    }

    func chooseExport(harmonyOnly: Bool) {
        guard let result, !isExporting else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(title ?? result.name) – \(harmonyOnly ? "Harmonies" : "Harmony Mix").wav"
        panel.allowedContentTypes = [.wav]
        panel.begin { response in
            if response == .OK, let destination = panel.url {
                self.export(result, to: destination, harmonyOnly: harmonyOnly)
            }
        }
    }

    private func export(_ result: ProcessedSong, to destination: URL, harmonyOnly: Bool) {
        let dry = Float(originalGain)
        let wet = harmoniesMuted ? 0 : Float(harmonyGain)
        isExporting = true
        Task {
            defer { isExporting = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try SongAudio.export(result, to: destination, harmonyOnly: harmonyOnly,
                                         originalGain: dry, harmonyGain: wet)
                }.value
                message = "Saved \(destination.lastPathComponent)."
            } catch {
                message = error.localizedDescription
            }
        }
    }

    deinit {
        job?.cancel()
        timer?.invalidate()
        originalPlayer?.stop()
        harmonyPlayer?.stop()
    }
}
