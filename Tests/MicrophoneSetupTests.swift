import AVFoundation
import Foundation

enum MicrophoneSetupTests {
    @MainActor
    static func run() throws {
        try permissionAndCancellation()
        try startupFailureAndRetry()
        try outputOnlyStartup()
        try routeRetryPolicy()
    }

    @MainActor
    private static func permissionAndCancellation() throws {
        let inputs = Inputs()
        let audio = inputs.makeAudio()
        audio.refreshMicrophoneStatus()
        try expect(audio.microphoneStatus.permission == .notDetermined &&
                   audio.microphoneStatus.deviceName == inputs.input?.name && inputs.input != nil &&
                   inputs.permissionPrompts.isEmpty && inputs.graphRequests.isEmpty,
                   "Refreshing unresolved access should show permission and device without prompting or opening input")

        let defaultInput = inputs.input
        inputs.input = nil
        audio.startMic()
        try expect(audio.microphoneStatus.device == .missing && !audio.isStarting && inputs.permissionPrompts.isEmpty,
                   "Starting without a microphone should report the missing device before asking for access")
        inputs.input = defaultInput

        audio.startMic()
        audio.startMic()
        try expect(audio.isStarting && audio.microphoneStatus.phase == .requestingPermission,
                   "Explicit start did not wait for the microphone prompt")
        try expect(inputs.permissionPrompts.count == 1 && inputs.graphRequests.isEmpty,
                   "Startup duplicated the permission prompt or opened audio too early")

        audio.stop()
        inputs.permission = .authorized
        inputs.permissionPrompts[0](true)
        try expect(audio.source == .idle && !audio.isStarting && inputs.graphRequests.isEmpty,
                   "A late microphone grant started audio after cancellation")

        for permission: CapturePermission in [.denied, .restricted, .unknown] {
            inputs.permission = permission
            audio.startMic()
            try expect(audio.microphoneStatus.permission == permission && audio.microphoneStatus.phase == .idle,
                       "Blocked microphone permission was not reported accurately")
        }
        try expect(inputs.permissionPrompts.count == 1 && inputs.graphRequests.isEmpty,
                   "Blocked permission requested access again or opened audio")

        inputs.permission = .notDetermined
        audio.startMic()
        try expect(inputs.permissionPrompts.count == 2, "Explicit retry did not request unresolved permission")
        inputs.permission = .denied
        inputs.permissionPrompts[1](false)
        try expect(audio.microphoneStatus.permission == .denied && audio.microphoneStatus.phase == .idle &&
                   !audio.isStarting, "A denied prompt did not return the microphone to idle")
    }

    @MainActor
    private static func startupFailureAndRetry() throws {
        let inputs = Inputs()
        inputs.permission = .authorized
        inputs.input = nil
        let audio = inputs.makeAudio()
        audio.startMic()
        try expect(audio.microphoneStatus.device == .missing && audio.microphoneStatus.problem == .noDevice &&
                   !audio.isStarting && inputs.graphRequests.isEmpty,
                   "Starting without a device reached the audio graph")

        inputs.input = MicrophoneInput(id: 12, name: "USB microphone")
        audio.refreshMicrophoneStatus()
        try expect(audio.microphoneStatus.device == .available("USB microphone") &&
                   audio.microphoneStatus.problem == nil && inputs.graphRequests.isEmpty,
                   "Plugging a new device in did not clear the missing-device state without starting")

        audio.startMic()
        try expect(audio.microphoneStatus.phase == .starting && inputs.graphRequests.count == 1,
                   "A retry did not reach the graph with the newly available device")
        let failure = GraphFailure()
        inputs.graphRequests[0](nil, failure)
        try expect(audio.microphoneStatus.problem == .failed(failure.localizedDescription) &&
                   audio.microphoneStatus.phase == .idle && !audio.isStarting && audio.source == .idle,
                   "A graph startup error did not leave a recoverable idle state")
        audio.refreshMicrophoneStatus()
        try expect(audio.microphoneStatus.problem != nil, "Refresh hid the failed startup before retry")

        audio.startMic()
        try expect(audio.microphoneStatus.problem == nil && inputs.graphRequests.count == 2,
                   "Explicit retry retained the prior graph error")
        audio.stop()
        audio.startMic()
        try expect(inputs.graphRequests.count == 3, "Cancellation did not allow a new microphone startup")
        inputs.graphRequests[1](nil, failure)
        try expect(audio.isStarting && audio.microphoneStatus.phase == .starting && audio.microphoneStatus.problem == nil,
                   "An obsolete graph completion overrode the latest startup")
        audio.stop()
    }

    @MainActor
    private static func outputOnlyStartup() throws {
        let inputs = Inputs()
        let audio = inputs.makeAudio()
        audio.startHand()
        audio.stop()
        audio.startDemo()
        audio.stop()
        try expect(inputs.graphRequests.count == 2 && inputs.permissionPrompts.isEmpty &&
                   inputs.permissionReads == 0 && inputs.deviceReads == 0,
                   "Hand or Demo startup queried the microphone or requested permission")
    }

    private static func routeRetryPolicy() throws {
        var recovery = AudioRouteRecovery()
        try expect(recovery.deviceChanged(at: 10) == .reconnect, "The first route loss should reconnect")
        try expect(recovery.deviceChanged(at: 10.1) == .ignore, "Route notifications should coalesce")
        recovery.beginReconnect(at: 10.25)
        try expect(recovery.deviceChanged(at: 10.5) == .stop, "Rapid route flapping should require an explicit retry")
        try expect(recovery.deviceChanged(at: 14.25) == .reconnect, "A later device change should have a fresh recovery opportunity")
        recovery.cancelScheduled()
        try expect(recovery.deviceChanged(at: 15) == .reconnect, "Cancellation left a retry permanently queued")
        recovery = AudioRouteRecovery()
        try expect(recovery.deviceChanged(at: 15.1) == .reconnect, "An explicit retry should reset route flapping protection")
    }

    private final class Inputs {
        var permission = CapturePermission.notDetermined
        var input: MicrophoneInput? = MicrophoneInput(id: 1, name: "Built-in microphone")
        var permissionReads = 0
        var deviceReads = 0
        var permissionPrompts: [(Bool) -> Void] = []
        var graphRequests: [(AVAudioUnit?, Error?) -> Void] = []

        func makeAudio() -> VocalAudio {
            VocalAudio(microphone: MicrophoneAccess(
                permission: { self.permissionReads += 1; return self.permission },
                requestAccess: { self.permissionPrompts.append($0) },
                defaultInput: { self.deviceReads += 1; return self.input }
            ), instantiateEffects: { self.graphRequests.append($0) })
        }
    }

    private struct GraphFailure: LocalizedError {
        let errorDescription: String? = "Audio fixture could not start"
    }
}
