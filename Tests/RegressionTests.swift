import Foundation

@main
enum RegressionTests {
    @MainActor
    static func main() async {
        let flags = CommandLine.arguments.dropFirst()
        let audioSmoke = flags.contains("--audio-smoke")
        let arguments = flags.filter { $0 != "--audio-smoke" }
        guard arguments.isEmpty || (arguments.count == 2 && arguments[0] == "--resources") else {
            fputs("usage: GestureStudioTests [--resources path] [--audio-smoke]\n", stderr)
            exit(2)
        }
        let resources = URL(fileURLWithPath: arguments.last ?? "Resources", isDirectory: true)
        var tests: [(String, () async throws -> Void)] = [
            ("Hand pitch and volume", GestureTests.pitchAndVolume),
            ("Lane boundaries and tracking loss", GestureTests.boundariesAndLoss),
            ("Camera cadence and restart", GestureTests.cameraCadence),
            ("Camera permission and cancellation", CameraSetupTests.permissionAndCancellation),
            ("Camera device failure and retry", CameraSetupTests.deviceFailureAndRetry),
            ("Microphone authorization and recovery", MicrophoneSetupTests.run),
            ("Setup status and accessible recovery actions", CaptureStatusTests.run),
            ("Two-hand effects", GestureTests.pinchEffects),
            ("Hand instrument and band", LiveAudioTests.handInstrument),
            ("Vocal render and monitor", LiveAudioTests.vocalRender),
            ("Band timing, reply, and release", LiveAudioTests.bandTiming),
            ("Chord detection and cancellation", SongTests.chords),
            ("Melody tracking and unvoiced input", SongTests.melody),
            ("Bundled demo, song analysis, and WAV export", { try SongTests.pipeline(resources: resources) })
        ]
        if audioSmoke { tests.append(("Native audio output and bundled demo", { try await NativeAudioTests.run() })) }
        var failed = 0
        let start = Date()
        for (name, test) in tests {
            do {
                try await test()
                print("PASS  \(name)")
            } catch {
                fputs("FAIL  \(name): \(error.localizedDescription)\n", stderr)
                failed += 1
            }
        }
        print(String(format: "%d/%d passed in %.1f s", tests.count - failed, tests.count, Date().timeIntervalSince(start)))
        if failed > 0 { exit(1) }
    }
}

struct TestFailure: LocalizedError {
    let errorDescription: String?

    init(_ description: String) { errorDescription = description }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) throws {
    if !condition() { throw TestFailure(message()) }
}

func expectCancellation(_ work: () throws -> Void) throws {
    do {
        try work()
    } catch is CancellationError {
        return
    }
    throw TestFailure("Expected CancellationError")
}

func hertz(_ midi: Double) -> Double {
    440 * exp2((midi - 69) / 12)
}
