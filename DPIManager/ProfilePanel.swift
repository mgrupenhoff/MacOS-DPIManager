import SwiftUI

/// The selected display's side of the window: a pinned header, sharp sizes and editors that
/// scroll, and the pinned revert bar, preview and actions. Built-in displays get sharp sizes
/// and a note instead of editors and actions.
struct ProfilePanel: View {
    let model: AppModel
    let display: Display

    var body: some View {
        let editor = model.editor(for: display)
        VStack(alignment: .leading, spacing: 0) {
            ProfileHeader(model: model, display: display)
                .padding(.horizontal, 22)
                .padding(.top, 38)
                .padding(.bottom, 14)
            Hairline()
            if let configError = model.configError {
                ConfigErrorBanner(message: configError)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    SharpSizesSection(model: model, display: display)
                    if let editor {
                        Hairline()
                        VStack(alignment: .leading, spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                SectionLabel(ProfileEditor.sectionHeading)
                                Caption(ProfileEditor.sectionSubtitle)
                            }
                            editors(of: editor)
                                .disabled(model.configError != nil)
                        }
                    } else {
                        Text("Built-in displays already have sharp HiDPI sizes. Plug in an external monitor to set one up.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let pending = model.pendingSwitch {
                Hairline()
                RevertBar(
                    pending: pending,
                    displayName: pending.displayID == display.id ? nil : pending.displayName,
                    onKeep: model.keepSwitch,
                    onRevert: model.revertSwitch
                )
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
            }
            if let editor {
                Hairline()
                ActionBar(model: model, editor: editor, display: display)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.mainBackground)
    }

    @ViewBuilder private func editors(of editor: ProfileEditor) -> some View {
        if editor.isEditable {
            VStack(alignment: .leading, spacing: 22) {
                SizesSection(editor: editor)
                if editor.showsDefaultSize { DefaultSizeSection(editor: editor) }
                AdvancedSection(editor: editor)
            }
        } else {
            Caption("This profile uses settings only config.json can change", color: Theme.textSecondary)
        }
    }
}

private struct ProfileHeader: View {
    let model: AppModel
    let display: Display

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(display.name)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(display.modelIDDescription)
                    .font(.system(size: 11).monospaced())
                    .foregroundStyle(Theme.textTertiary)
            }
            if !display.modeLine.isEmpty {
                Text(display.modeLine)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
            }
            if !display.isBuiltin {
                statusLine
                if model.sharesModel(display) {
                    Caption("Applies to every \(display.name)")
                }
            }
        }
    }

    private var statusLine: some View {
        let status = model.savedStatus(for: display)
        return HStack(spacing: 5) {
            Text(status.headerText)
            StatusSymbol(status: status)
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.textSecondary)
    }
}

private struct ConfigErrorBanner: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 12))
            .foregroundStyle(Theme.warning)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, 8)
            .background(Theme.warning.opacity(0.12))
    }
}

private struct RevertBar: View {
    let pending: PendingSwitch
    let displayName: String?
    let onKeep: () -> Void
    let onRevert: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.periodic(from: pending.deadline.addingTimeInterval(-AppModel.revertDelay), by: 1)) { context in
                let secondsLeft = Int(pending.deadline.timeIntervalSince(context.date).rounded())
                Text(AppModel.revertPrompt(size: pending.new.pointSize, displayName: displayName, secondsLeft: secondsLeft))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Revert", action: onRevert)
                .buttonStyle(PanelButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("Keep", action: onKeep)
                .buttonStyle(PanelButtonStyle(isPrimary: true))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .card(Theme.surfaceElevated)
    }
}
