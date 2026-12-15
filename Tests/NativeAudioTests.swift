import AVFoundation
import Foundation

enum NativeAudioTests {
    @MainActor
    static func run() async throws {
        let audio = VocalAudio()
        let micPermission = AVCaptureDevice.authorizationStatus(for: .audio)
        let cameraPermission = AVCaptureDevice.authorizationStatus(for: .video)
        defer { audio.stop() }

        audio.setConductor(enabled: true, level: 0, tonic: 0, minor: false, tempo: 104)
        audio.startHand()
        audio.setMonitorMuted(true)
        try await wait(for: "muted Hand output", audio: audio) {
            audio.source == .hand && audio.isMonitorMuted
        }
        try require(audio.inputDeviceName == nil, "Hand mode opened an audio input")

        audio.setHandNote(60)
        try await wait(for: "C4 over C major", audio: audio) {
            audio.inputNote == 60 && audio.arrangement.chordRoot == 0 && audio.inputLevel > 0.01
        }
        audio.setHandNote(71)
        audio.setConductor(enabled: true, level: 0.53, tonic: 0, minor: false, tempo: 104)
        try await wait(for: "B4 over G major", audio: audio) {
            audio.inputNote == 71 && audio.arrangement.chordRoot == 7 && audio.conductorLevel > 0.52 &&
                audio.arrangement.keysLevel > 0.01 && audio.level == 0
        }
        audio.setHandNote(nil)
        try await wait(for: "Hand note release", audio: audio) {
            audio.inputNote == nil && audio.inputLevel < 0.004 && !audio.arrangement.isFollowing
        }
        audio.stop()
        try require(audio.source == .idle && !audio.isStarting, "Stopping Hand did not return to idle")
        print("PASS Native Hand output, C → G chord change, gain, mute and release")

        try require(Bundle.main.url(forResource: "Demo Lead", withExtension: "wav") != nil,
                    "The app bundle could not find Demo Lead.wav")
        audio.setConductor(enabled: true, level: 0, tonic: 2, minor: false, tempo: 86)
        audio.startDemo()
        audio.setMonitorMuted(true)
        try await wait(for: "bundled vocal demo", audio: audio) {
            audio.source == .demo && audio.inputNote != nil && audio.arrangement.isFollowing
        }
        try require(audio.inputDeviceName == nil && audio.isMonitorMuted, "Demo used audio input or unmuted output")
        try require(AVCaptureDevice.authorizationStatus(for: .audio) == micPermission &&
                    AVCaptureDevice.authorizationStatus(for: .video) == cameraPermission,
                    "The output smoke test changed a privacy permission")
        print("PASS Native bundled demo and unchanged camera/microphone permissions")
    }

    @MainActor
    private static func wait(for operation: String, audio: VocalAudio, until ready: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(6))
        while !ready() {
            if let message = audio.message { throw Failure("\(operation): \(message)") }
            if clock.now >= deadline { throw Failure("Timed out waiting for \(operation)") }
            try await clock.sleep(for: .milliseconds(15))
        }
    }

    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }

        init(_ message: String) { self.message = message }
    }
}
