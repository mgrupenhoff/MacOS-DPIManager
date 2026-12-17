import AppKit
import SwiftUI

/// The pinned bottom of the panel: what installing would change, the model's last error, and the buttons.
struct ActionBar: View {
    let model: AppModel
    let editor: ProfileEditor
    let display: Display
    @State private var confirmsRemove = false

    var body: some View {
        let primaryAction = model.primaryAction(for: editor)
        VStack(alignment: .leading, spacing: 10) {
            if let preview = model.preview(for: editor) { PreviewLine(preview: preview) }
            if let error = model.error(for: editor) { Caption(error, color: Theme.danger) }
            if case .disabled(let reason) = primaryAction { Caption(reason) }
            buttons(primaryAction)
        }
        .alert("Remove the override for \(display.name)?", isPresented: $confirmsRemove) {
            Button("Remove", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The override is backed up, and the profile is removed from config.json, so `DPIManager install` won't put it back. You can install it again from this window.")
        }
    }

    private func buttons(_ primaryAction: AppModel.PrimaryAction) -> some View {
        HStack(spacing: 8) {
            Button("Discard changes", action: editor.discard)
                .disabled(!editor.isDirty || model.isBusy)
            Spacer()
            if model.isBusy { ProgressView().controlSize(.small) }
            Button("Remove override") { confirmsRemove = true }
                .disabled(!model.canRemove(editor))
            primaryButton(primaryAction)
        }
        .buttonStyle(PanelButtonStyle())
    }

    @ViewBuilder private func primaryButton(_ primaryAction: AppModel.PrimaryAction) -> some View {
        switch primaryAction {
        case .install:
            Button("Install", action: install).buttonStyle(PanelButtonStyle(isPrimary: true))
        case .saveProfile:
            Button("Save profile") { model.saveProfile(editor) }.buttonStyle(PanelButtonStyle(isPrimary: true))
        case .upToDate, .disabled:
            Button("Install") {}.buttonStyle(PanelButtonStyle(isPrimary: true)).disabled(true)
        }
    }

    private func install() {
        Task { await model.install(editor) }
    }

    private func remove() {
        Task { await model.remove(editor) }
    }
}

/// The preview's heading, summary and grouped details behind a disclosure.
private struct PreviewLine: View {
    let preview: OverridePreview
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                SectionLabel("Preview")
                Spacer()
                if !preview.groups.isEmpty {
                    DisclosureLink("Details", isExpanded: $showsDetails)
                }
                Button("Copy", action: copy)
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.accent)
            }
            if showsDetails && !preview.groups.isEmpty {
                BoundedList(maxHeight: 160) {
                    Text(expandedText)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            } else {
                Text(preview.summary)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .onChange(of: preview.groups.isEmpty) { _, isEmpty in
            if isEmpty { showsDetails = false }
        }
    }

    private var expandedText: AttributedString {
        var result = styled(preview.summary, font: .system(size: 12), color: Theme.textPrimary)
        for group in preview.groups {
            result.append(styled("\n\n\(group.title)", font: .system(size: 11, weight: .semibold), color: Theme.textPrimary))
            if !group.lines.isEmpty {
                result.append(styled("\n" + group.lines.joined(separator: "\n"),
                                     font: .system(size: 11).monospaced(), color: Theme.textSecondary))
            }
        }
        return result
    }

    private func styled(_ text: String, font: Font, color: Color) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.font = font
        attributed.foregroundColor = color
        return attributed
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(preview.plainText, forType: .string)
    }
}
