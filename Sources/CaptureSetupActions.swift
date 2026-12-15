import AppKit
import SwiftUI

@MainActor
func openCapturePrivacySettings(for kind: CaptureKind) {
    let anchor = kind == .camera ? "Privacy_Camera" : "Privacy_Microphone"
    let workspace = NSWorkspace.shared
    if let privacy = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"),
       workspace.open(privacy) { return }
    if let settings = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
        workspace.open(settings)
    }
}

struct LiveCaptureSetup: View {
    @ObservedObject var camera: HandCamera
    @ObservedObject var audio: VocalAudio
    let cameraAction: (CaptureAction) -> Void
    let microphoneAction: (CaptureAction) -> Void
    let refresh: () -> Void

    var body: some View {
        CaptureSetupView(items: [
            .init(kind: .camera, status: camera.captureStatus, perform: cameraAction),
            .init(kind: .microphone, status: audio.microphoneStatus, perform: microphoneAction)
        ], refresh: refresh)
        .frame(width: 490)
    }
}

struct SongCameraSetup: View {
    @ObservedObject var camera: HandCamera

    var body: some View {
        CaptureSetupView(items: [
            .init(kind: .camera, status: camera.captureStatus, perform: perform)
        ], refresh: camera.refreshSetup)
        .frame(width: 440)
    }

    private func perform(_ action: CaptureAction) {
        switch action {
        case .enable, .start: camera.start()
        case .retry: camera.retry()
        case .cancel, .stop: camera.stop()
        case .recheck: camera.refreshSetup()
        case .privacySettings: openCapturePrivacySettings(for: .camera)
        }
    }
}
