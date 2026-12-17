import AppKit
import SwiftUI

/// The sharp (HiDPI) sizes macOS offers the selected display, with one-click switching,
/// an optional toggle for odd sizes, and a read-only disclosure of every public mode.
struct SharpSizesSection: View {
    let model: AppModel
    let display: Display
    @State private var showsAllModes = false
    @State private var showsOddSizes: Bool

    /// Built-in panels start with odd sizes shown: Apple's list for them is short and their
    /// density hides odd scaling. The panel is rebuilt per display (`.id`), so this runs per display.
    init(model: AppModel, display: Display) {
        self.model = model
        self.display = display
        _showsOddSizes = State(initialValue: display.isBuiltin)
    }

    var body: some View {
        let list = model.sharpSizes(for: display, includeOdd: showsOddSizes)
        let canSwitch = model.canSwitch(display)

        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    SectionLabel(SharpSizes.heading)
                    Spacer()
                    if !display.modes.isEmpty {
                        DisclosureLink("All modes", isExpanded: $showsAllModes)
                        if showsAllModes {
                            Button("Copy", action: copyAllModes)
                                .buttonStyle(.plain)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.accent)
                        }
                    }
                }
                Caption(SharpSizes.subtitle)
            }

            if showsAllModes && !display.modes.isEmpty {
                BoundedList(maxHeight: 160) {
                    Text(allModesText)
                        .font(.system(size: 11).monospaced())
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            if list.unsharpCurrent != nil || !list.rows.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if let mode = list.unsharpCurrent {
                        UnsharpCurrentRowView(mode: mode, nativeSize: display.nativeSize,
                                              nextStep: list.unsharpNextStep(isBuiltin: display.isBuiltin))
                        if !list.rows.isEmpty { Hairline() }
                    }
                    ForEach(list.rows) { row in
                        if row.id != list.rows.first?.id { Hairline() }
                        SharpSizeRowView(row: row, nativeSize: display.nativeSize, canSwitch: canSwitch,
                                         notOfferedText: notOfferedText) {
                            if let mode = row.mode {
                                model.switchMode(display, to: mode)
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .card()
            }

            if list.rows.isEmpty && !display.isBuiltin && !list.hasToggleableOdd {
                Text(SharpSizes.emptyText)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let toggleText = list.oddSizesToggleText {
                Button(toggleText) { showsOddSizes.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.accent)
            }

            if display.isMirrored {
                Caption(SharpSizes.mirroredText, color: Theme.textSecondary)
            }

            if let error = model.modeError(for: display) {
                Caption(error, color: Theme.danger)
            }
        }
        .onChange(of: display.modes.isEmpty) { _, isEmpty in
            if isEmpty { showsAllModes = false }
        }
        .onChange(of: list.hasToggleableOdd) { _, hasOdd in
            if !hasOdd { showsOddSizes = false }
        }
    }

    private var allModesText: String {
        display.sortedModes
            .map { $0.listLine(current: display.currentMode) }
            .joined(separator: "\n")
    }

    private var notOfferedText: String {
        SharpSizeRow.notOfferedText(awaitingReplug: model.isAwaitingReplug(display))
    }

    private func copyAllModes() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(allModesText, forType: .string)
    }
}

/// The mode in use when it isn't sharp: not clickable, styled as a warning.
private struct UnsharpCurrentRowView: View {
    let mode: DisplayMode
    let nativeSize: PixelSize?
    let nextStep: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: "circle.inset.filled")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.warning)
                    .frame(width: 14)
                Text(mode.unsharpLabel(native: nativeSize))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("in use")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.warning)
            }
            Caption(mode.unsharpExplanation(native: nativeSize, nextStep: nextStep), color: Theme.warning)
                .padding(.leading, 22)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warning.opacity(0.10))
    }
}

private struct SharpSizeRowView: View {
    let row: SharpSizeRow
    let nativeSize: PixelSize?
    let canSwitch: Bool
    let notOfferedText: String
    let action: () -> Void

    private var isOffered: Bool { row.mode != nil }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Image(systemName: row.isCurrent ? "circle.inset.filled" : "circle")
                        .font(.system(size: 12))
                        .foregroundStyle(indicatorColor)
                        .frame(width: 14)
                    Text(row.size.displayText(native: nativeSize))
                        .font(.system(size: 12, weight: row.isCurrent ? .medium : .regular).monospacedDigit())
                        .foregroundStyle(isOffered ? Theme.textPrimary : Theme.textTertiary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if row.isCurrent {
                        Text("in use")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.accent)
                    }
                }
                if !isOffered {
                    Caption(notOfferedText, color: Theme.textTertiary)
                        .padding(.leading, 22)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(row.isCurrent ? Theme.accent.opacity(0.10) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canSwitch || !isOffered || row.isCurrent)
        .opacity(!canSwitch && isOffered && !row.isCurrent ? 0.55 : 1)
    }

    private var indicatorColor: Color {
        if row.isCurrent { return Theme.accent }
        return isOffered ? Theme.textTertiary : Theme.textTertiary.opacity(0.5)
    }
}
