enum CaptureStatusTests {
    static func run() throws {
        for kind in CaptureKind.allCases {
            let device = CaptureDevice.available("Built-in \(kind.title)")
            let states: [(CaptureStatus, CaptureAction, String)] = [
                (CaptureStatus(), .recheck, "Permission not checked"),
                (CaptureStatus(permission: .notDetermined, device: device), .enable, "Permission needed"),
                (CaptureStatus(permission: .notDetermined, device: .missing), .recheck, "No \(kind.rawValue) found"),
                (CaptureStatus(permission: .denied, device: device), .privacySettings, "Permission denied"),
                (CaptureStatus(permission: .restricted, device: device), .recheck, "Access restricted"),
                (CaptureStatus(permission: .authorized, device: device), .start, "Ready"),
                (CaptureStatus(permission: .authorized, device: device, problem: .unavailable), .retry, "Device unavailable"),
                (CaptureStatus(permission: .authorized, device: device, problem: .interrupted), .retry, "Capture interrupted"),
                (CaptureStatus(permission: .authorized, device: .missing, problem: .disconnected), .recheck, "Device disconnected"),
                (CaptureStatus(permission: .authorized, device: device, phase: .running), .stop, "Active"),
                (CaptureStatus(permission: .authorized, device: device, phase: .reconnecting), .cancel, "Reconnecting"),
                (CaptureStatus(permission: .authorized, device: device, problem: .recoveryFailed), .retry, "Reconnection failed")
            ]
            for (status, action, title) in states {
                try expect(status.action(for: kind) == action, "\(kind.title) '\(title)' offers the wrong action")
                try expect(status.title(for: kind) == title, "\(kind.title) does not distinguish '\(title)'")
            }
            let denied = CaptureStatus(permission: .denied, device: device)
            try expect(denied.detail(for: kind)?.contains("Privacy & Security → \(kind.title)") == true,
                       "\(kind.title) denial is missing the permission recovery path")
            try expect(denied.needsAttention && denied.blocksStart, "Denied access should block capture")

            let waiting = CaptureStatus(permission: .notDetermined, phase: .requestingPermission)
            try expect(waiting.action(for: kind) == .cancel && waiting.detail(for: kind)?.contains("macOS") == true,
                       "The pending \(kind.rawValue) permission prompt needs an explicit cancel action and explanation")

            let recovered = CaptureStatus(permission: .authorized, device: device)
            try expect(!recovered.needsAttention && !recovered.blocksStart && recovered.deviceName == "Built-in \(kind.title)",
                       "A recovered \(kind.rawValue) should display its name and be ready to start")
        }

        let trackingFailure = CaptureStatus(permission: .authorized, device: .available("Camera"),
                                            phase: .running, problem: .trackingUnavailable)
        try expect(trackingFailure.needsAttention && trackingFailure.action(for: .camera) == .retry,
                   "A running camera should allow tracking recovery")
    }
}
