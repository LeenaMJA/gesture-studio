import AVFoundation
import Foundation

enum CameraSetupTests {
    @MainActor
    static func permissionAndCancellation() async throws {
        let device = Fixture(permission: .notDetermined, name: "Built-in Camera")
        let camera = device.makeCamera()
        try expect(camera.captureStatus.action(for: .camera) == .enable, "Unchecked camera should offer permission")
        camera.refreshSetup()
        try expect(device.requests == 0 && device.starts == 0, "Checking camera setup asked for permission or started capture")

        device.name = nil
        camera.start()
        try expect(camera.captureStatus.device == .missing && !camera.isStarting && device.requests == 0,
                   "Starting without a camera should report the missing device before asking for access")
        device.name = "Built-in Camera"

        camera.start()
        try expect(camera.captureStatus.phase == .requestingPermission && device.requests == 1,
                   "Camera did not wait for the permission request")
        let cancelledRequest = device.permissionReply
        camera.stop()
        camera.start()
        try expect(camera.captureStatus.phase == .requestingPermission && device.requests == 2,
                   "A cancelled request blocked the next start")
        cancelledRequest?(true)
        await drainCallbacks()
        try expect(camera.captureStatus.phase == .requestingPermission && device.starts == 0,
                   "A permission response from an earlier request opened the camera")

        device.permission = .denied
        device.permissionReply?(false)
        await drainCallbacks()
        try expect(camera.captureStatus.permission == .denied && camera.captureStatus.phase == .idle,
                   "Denied permission left camera start pending")
        try expect(camera.captureStatus.action(for: .camera) == .privacySettings && device.starts == 0,
                   "Camera denial should point to Privacy Settings without opening capture")

        device.permission = .restricted
        camera.start()
        try expect(camera.captureStatus.permission == .restricted && device.requests == 2 && device.starts == 0,
                   "Restricted permission should stay separate from denial and never prompt")

        device.permission = .authorized
        camera.refreshSetup()
        try expect(camera.captureStatus.action(for: .camera) == .start && device.starts == 0,
                   "Returning from Privacy Settings started the camera without an explicit action")
        camera.start()
        camera.stop()
        await drainCallbacks()
        try expect(device.starts == 0 && camera.captureStatus.phase == .idle,
                   "Cancelling a queued start still opened the camera")

        device.permission = .notDetermined
        camera.start()
        device.permission = .authorized
        device.permissionReply?(true)
        await drainCallbacks()
        try expect(camera.isRunning && camera.captureStatus.device == .available("Built-in Camera"),
                   "Granting camera permission did not resume start with the active device name")

        device.permission = .denied
        camera.refreshSetup()
        await drainCallbacks()
        try expect(!camera.isRunning && camera.captureStatus.permission == .denied && device.stops == 1,
                   "A permission revocation did not stop the running camera")
    }

    @MainActor
    static func deviceFailureAndRetry() async throws {
        let device = Fixture(permission: .authorized, name: nil)
        let camera = device.makeCamera()
        camera.start()
        try expect(camera.captureStatus.problem == .noDevice && camera.captureStatus.device == .missing && device.starts == 0,
                   "Missing camera should report a missing device without opening hardware")

        device.name = "USB Camera"
        camera.refreshSetup()
        try expect(camera.captureStatus.problem == nil && camera.captureStatus.device == .available("USB Camera") && device.starts == 0,
                   "Rechecking a newly available camera should prepare, without starting, capture")
        device.startError = NSError(domain: AVFoundationErrorDomain,
                                    code: AVError.Code.deviceInUseByAnotherApplication.rawValue)
        camera.start()
        await drainCallbacks()
        try expect(camera.captureStatus.problem == .unavailable && !camera.isRunning && !camera.isStarting,
                   "A busy device should report an actionable failure and leave capture idle")

        device.startError = nil
        camera.retry()
        await drainCallbacks()
        try expect(camera.isRunning && camera.captureStatus.problem == nil && device.starts == 2,
                   "Retry did not clear a recoverable device failure")

        device.name = nil
        device.runtimeError(.deviceWasDisconnected, in: camera)
        await drainCallbacks()
        try expect(camera.captureStatus.problem == .disconnected && camera.captureStatus.device == .missing &&
                   !camera.isRunning && camera.hands.isEmpty && camera.conductingHands.isEmpty,
                   "A runtime disconnect should roll back the active camera and hand controls")

        device.name = "Replacement Camera"
        camera.refreshSetup()
        try expect(camera.captureStatus.action(for: .camera) == .retry && device.starts == 2,
                   "Connecting a replacement should offer Retry without opening the camera")
        camera.retry()
        await drainCallbacks()
        try expect(camera.isRunning && camera.captureStatus.device == .available("Replacement Camera"),
                   "Retry did not choose the current camera")

        device.notifications.post(name: .AVCaptureSessionWasInterrupted, object: camera.session)
        camera.stop()
        camera.start()
        await drainCallbacks()
        try expect(camera.isRunning && camera.captureStatus.problem == nil,
                   "An interruption notification from the old run overwrote the new start")

        device.notifications.post(name: .AVCaptureSessionDidStopRunning, object: camera.session)
        await drainCallbacks()
        try expect(!camera.isRunning && camera.captureStatus.problem == .interrupted,
                   "A camera that stopped without a runtime error was left marked active")
        camera.retry()
        await drainCallbacks()
        try expect(camera.isRunning && camera.captureStatus.problem == nil && device.starts == 5,
                   "An interrupted session did not recover on retry")
        camera.stop()
        await drainCallbacks()
    }

    // The fixture's capture and status callbacks use one FIFO queue, independent of the clock.
    @MainActor
    private static func drainCallbacks() async {
        for _ in 0..<4 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    private final class Fixture {
        let notifications = NotificationCenter()
        var permission: AVAuthorizationStatus
        var name: String?
        var startError: Error?
        var permissionReply: ((Bool) -> Void)?
        var requests = 0
        var starts = 0
        var stops = 0

        init(permission: AVAuthorizationStatus, name: String?) {
            self.permission = permission
            self.name = name
        }

        func makeCamera() -> HandCamera {
            let backend = HandCameraBackend(
                authorization: { self.permission },
                requestAccess: { reply in
                    self.permissionReply = reply
                    self.requests += 1
                },
                defaultDeviceName: { self.name },
                start: { _, _ in
                    self.starts += 1
                    if let error = self.startError { throw error }
                    guard let name = self.name else { throw HandCameraBackend.Failure(problem: .noDevice) }
                    return HandCameraBackend.Device(id: name, name: name)
                },
                stop: { _ in self.stops += 1 }
            )
            return HandCamera(backend: backend, notifications: notifications, captureQueue: .main)
        }

        func runtimeError(_ error: AVError.Code, in camera: HandCamera) {
            notifications.post(name: .AVCaptureSessionRuntimeError, object: camera.session,
                               userInfo: [AVCaptureSessionErrorKey: NSError(domain: AVFoundationErrorDomain,
                                                                            code: error.rawValue)])
        }
    }
}
