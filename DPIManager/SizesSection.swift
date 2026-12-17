import SwiftUI

/// The checklist of sizes to install and their warnings.
struct SizesSection: View {
    @Bindable var editor: ProfileEditor

    var body: some View {
        let checklist = editor.checklist
        VStack(alignment: .leading, spacing: 10) {
            if !checklist.rows.isEmpty {
                Caption(SizeChecklist.sharpnessCaption)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(checklist.rows) { row in
                        if row.id != checklist.rows.first?.id { Hairline() }
                        SizeChecklistRowView(row: row, nativeSize: editor.nativeSize) {
                            editor.setChecked(row.size, $0)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .card()
            }
            if let hiddenOddLine = checklist.hiddenOddLine {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(hiddenOddLine)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(SizeChecklist.showHiddenOddLabel) { editor.showsOddSizes = true }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }
            }
            if let warning = editor.wideSizeWarning { Caption(warning, color: Theme.warning) }
        }
    }
}

private struct SizeChecklistRowView: View {
    let row: SizeChecklistRow
    let nativeSize: PixelSize?
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Toggle(row.size.displayText(native: nativeSize), isOn: Binding(
                get: { row.isChecked },
                set: onToggle
            ))
            .toggleStyle(.checkbox)
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(Theme.textPrimary)
            .disabled(row.isLocked)
            Spacer(minLength: 8)
            if let tag = row.tagText {
                HStack(spacing: 4) {
                    if row.isLocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9.5))
                    }
                    Text(tag)
                        .font(.system(size: 11))
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(tagColor)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tagColor: Color {
        switch row.tag {
        case .willBeRemoved: Theme.warning
        case .ownedByMacOS: Theme.textTertiary
        case .availableNow, .none: Theme.textSecondary
        }
    }
}

/// Which size macOS should mark "Default" in System Settings.
struct DefaultSizeSection: View {
    @Bindable var editor: ProfileEditor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Default size", selection: $editor.defaultSize) {
                ForEach(editor.defaultSizeOptions, id: \.self) { option in
                    Text(option.label).tag(option)
                }
            }
            .fixedSize()
            Caption("Marked 'Default' in System Settings after you replug.")
        }
    }
}
