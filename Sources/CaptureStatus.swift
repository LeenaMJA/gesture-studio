import AVFoundation

enum CaptureKind: String, CaseIterable, Equatable {
    case camera
    case microphone

    var title: String { rawValue.capitalized }
}

enum CapturePermission: Equatable {
    case unknown, notDetermined, authorized, denied, restricted

    init(_ status: AVAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .authorized: self = .authorized
        case .denied: self = .denied
        case .restricted: self = .restricted
        @unknown default: self = .unknown
        }
    }
}

enum CaptureDevice: Equatable {
    case unknown, missing, available(String)
}

enum CapturePhase: Equatable {
    case idle, requestingPermission, starting, running, reconnecting
}

enum CaptureProblem: Equatable {
    case noDevice, unavailable, interrupted, disconnected, recoveryFailed, trackingUnavailable
    case failed(String)
}

enum CaptureAction: Equatable {
    case enable, start, retry, privacySettings, recheck, cancel, stop

    func title(for kind: CaptureKind) -> String {
        switch self {
        case .enable: "Enable \(kind.rawValue)"
        case .start: "Start \(kind.rawValue)"
        case .retry: "Retry \(kind.rawValue)"
        case .privacySettings: "Open Privacy Settings"
        case .recheck: "Recheck"
        case .cancel: "Cancel \(kind.rawValue) setup"
        case .stop: "Stop \(kind.rawValue)"
        }
    }
}

struct CaptureStatus: Equatable {
    var permission: CapturePermission = .unknown
    var device: CaptureDevice = .unknown
    var phase: CapturePhase = .idle
    var problem: CaptureProblem? = nil

    var deviceName: String? {
        if case let .available(name) = device { return name }
        return nil
    }

    var needsAttention: Bool {
        problem != nil || permission == .denied || permission == .restricted || device == .missing
    }

    var blocksStart: Bool {
        permission == .denied || permission == .restricted || device == .missing
    }

    func action(for kind: CaptureKind) -> CaptureAction {
        switch phase {
        case .requestingPermission, .starting, .reconnecting: return .cancel
        case .running: return problem == .trackingUnavailable ? .retry : .stop
        case .idle: break
        }
        switch permission {
        case .denied: return .privacySettings
        case .restricted, .unknown: return .recheck
        case .notDetermined: return device == .missing ? .recheck : .enable
        case .authorized:
            if device == .missing || problem == .noDevice { return .recheck }
            if problem != nil { return .retry }
            return device == .unknown ? .recheck : .start
        }
    }

    func title(for kind: CaptureKind) -> String {
        switch phase {
        case .requestingPermission: return "Waiting for permission"
        case .starting: return "Starting"
        case .reconnecting: return "Reconnecting"
        case .running: return problem == .trackingUnavailable ? "Tracking unavailable" : "Active"
        case .idle: break
        }
        switch permission {
        case .denied: return "Permission denied"
        case .restricted: return "Access restricted"
        case .unknown: return "Permission not checked"
        case .notDetermined, .authorized: break
        }
        if problem == .disconnected { return "Device disconnected" }
        if device == .missing || problem == .noDevice { return "No \(kind.rawValue) found" }
        switch problem {
        case .unavailable: return "Device unavailable"
        case .interrupted: return "Capture interrupted"
        case .recoveryFailed: return "Reconnection failed"
        case .trackingUnavailable: return "Tracking unavailable"
        case .failed: return "Couldn’t start"
        case .disconnected, .noDevice, nil: break
        }
        if permission == .notDetermined { return "Permission needed" }
        return device == .unknown ? "Device not checked" : "Ready"
    }

    func detail(for kind: CaptureKind) -> String? {
        switch phase {
        case .requestingPermission: return "Respond to the macOS \(kind.rawValue) permission prompt."
        case .starting, .reconnecting: return nil
        case .running where problem == nil: return nil
        case .running, .idle: break
        }
        switch permission {
        case .denied: return "Allow Gesture Studio in System Settings → Privacy & Security → \(kind.title)."
        case .restricted: return "macOS restricts \(kind.rawValue) access on this Mac."
        case .unknown: return "Recheck to read \(kind.rawValue) permission from macOS."
        case .authorized, .notDetermined: break
        }
        if device == .missing || problem == .noDevice {
            return "Connect a \(kind.rawValue), then recheck."
        }
        switch problem {
        case .unavailable: return "Check the \(kind.rawValue) connection or close an app using it, then retry."
        case .interrupted: return "Wait for the \(kind.rawValue) to become available, then retry."
        case .disconnected: return "Reconnect the \(kind.rawValue) or use a different device, then retry."
        case .recoveryFailed: return "Check your \(kind.rawValue) connection, then retry."
        case .trackingUnavailable: return "Tracking stopped. Retry the camera to resume hand control."
        case let .failed(message): return message
        case .noDevice, nil: break
        }
        return nil
    }
}
