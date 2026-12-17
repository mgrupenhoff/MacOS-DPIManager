import SwiftUI

/// What an install changed and what to do next.
struct InstallResultSheet: View {
    let result: PlanResult
    @Environment(\.dismiss) private var dismiss

    private static let displaysSettings = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Override installed")
                .font(.system(size: 16, weight: .semibold))
            changes
            if result.enabledDisplayResolution {
                Text("HiDPI support was turned on. Restart your Mac for it to take effect.")
                    .font(.system(size: 12.5, weight: .medium))
            }
            Text("Unplug and replug the monitor. If the new sizes don't appear, restart your Mac. Then choose a size in System Settings › Displays; if you see only a few choices, right-click them and choose Show List (or turn on Show all resolutions).")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Displays Settings") { NSWorkspace.shared.open(Self.displaysSettings) }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(PanelButtonStyle(isPrimary: true))
                    .keyboardShortcut(.defaultAction)
            }
            .buttonStyle(PanelButtonStyle())
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(22)
        .frame(width: 460)
        .background(Theme.mainBackground)
    }

    private var changes: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(result.written, id: \.self) { Text("Wrote \($0)") }
            ForEach(result.removed, id: \.self) { Text("Removed \($0)") }
            ForEach(result.backups, id: \.self) { Text("The previous file was backed up to \($0)") }
        }
        .font(.system(size: 11).monospaced())
        .foregroundStyle(Theme.textSecondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension PlanResult: Identifiable {
    /// Backup folders are timestamped, so each install's outcome differs.
    var id: [String] { written + removed + backups }
}
