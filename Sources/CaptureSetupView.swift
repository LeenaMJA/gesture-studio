import Accessibility
import SwiftUI

struct CaptureSetupView: View {
    struct Item: Identifiable {
        let kind: CaptureKind
        let status: CaptureStatus
        let perform: (CaptureAction) -> Void

        var id: CaptureKind { kind }
    }

    let items: [Item]
    let refresh: () -> Void
    @Environment(\.dismiss) private var dismiss

    private let surface = Color(red: 0.078, green: 0.075, blue: 0.092)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text(heading)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: refresh) {
                    Label("Recheck", systemImage: "arrow.clockwise")
                }
                .buttonStyle(StudioButton(small: true))
                .accessibilityLabel("Recheck device status")
                .accessibilityIdentifier("studio.setup.recheck")
            }
            VStack(spacing: 0) {
                ForEach(items) { item in
                    if item.id != items.first?.id { Divider() }
                    Row(item: item)
                        .padding(12)
                }
            }
            .background(surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(line).allowsHitTesting(false) }
            Button("Done") { dismiss() }
                .buttonStyle(StudioButton(small: true))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("studio.setup.done")
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(14)
        .foregroundStyle(paper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studio.setup")
    }

    private var heading: String {
        if items.count == 1, let item = items.first { return "\(item.kind.title) setup" }
        return "Camera and microphone setup"
    }

    struct Row: View {
        let item: Item

        var body: some View {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: item.kind == .camera ? "video" : "mic")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 22, height: 24)
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(item.kind.title)
                            .font(.system(size: 13, weight: .semibold))
                            .accessibilityHidden(true)
                        Spacer(minLength: 0)
                        Button(action.title(for: item.kind)) { item.perform(action) }
                            .buttonStyle(StudioButton(small: true))
                            .fixedSize()
                            .accessibilityLabel(actionLabel)
                            .accessibilityIdentifier("studio.setup.\(item.kind.rawValue).action")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            if isWorking {
                                ProgressView()
                                    .controlSize(.mini)
                                    .accessibilityHidden(true)
                            }
                            Text(status)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(accent)
                        }
                        if let device {
                            Text(device)
                                .font(.system(size: 12))
                                .foregroundStyle(paper)
                        }
                        if let detail {
                            Text(detail)
                                .font(.system(size: 12))
                                .foregroundStyle(muted)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(item.kind.title)
                    .accessibilityValue(spokenStatus)
                    .accessibilityIdentifier("studio.setup.\(item.kind.rawValue).status")
                    .accessibilitySortPriority(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .contain)
            .onChange(of: spokenStatus) { _, current in
                AccessibilityNotification.Announcement("\(item.kind.title). \(current)").post()
            }
        }

        private var action: CaptureAction { item.status.action(for: item.kind) }
        private var actionLabel: String {
            switch action {
            case .privacySettings: "Open \(item.kind.rawValue) privacy settings"
            case .recheck: "Recheck \(item.kind.rawValue) status"
            default: action.title(for: item.kind)
            }
        }
        private var status: String { item.status.title(for: item.kind) }
        private var detail: String? { item.status.detail(for: item.kind) }

        private var device: String? {
            guard let name = item.status.deviceName, !name.isEmpty,
                  !status.localizedStandardContains(name), detail?.localizedStandardContains(name) != true else {
                return nil
            }
            return name
        }

        private var spokenStatus: String { [status, device, detail].compactMap { $0 }.joined(separator: ". ") }

        private var accent: Color {
            if item.status.needsAttention { return coral }
            return item.status.phase == .running ? mint : muted
        }

        private var isWorking: Bool {
            switch item.status.phase {
            case .requestingPermission, .starting, .reconnecting: true
            case .idle, .running: false
            }
        }
    }
}
