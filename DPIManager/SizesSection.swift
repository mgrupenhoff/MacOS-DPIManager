import SwiftUI

/// The range of sizes, the extra sizes and their warnings.
struct SizesSection: View {
    @Bindable var editor: ProfileEditor
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel("Sizes (looks like, sharp HiDPI)")
                Caption("px/pt is native pixels per point: higher is sharper text and a bigger interface. 'even' marks sizes macOS scales by a simple ratio, which tends to look more uniform.")
            }
            if !editor.candidateSizes.isEmpty {
                // Side by side when they fit; the annotated sizes make them too wide for a narrow window.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { pickers }
                    VStack(alignment: .leading, spacing: 8) { pickers }
                }
                if editor.showsIncludeUnevenSizes {
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("Include sizes that don't scale evenly", isOn: $editor.includeUnevenSizes)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textPrimary)
                        Caption("Less uniform: thin lines can look slightly uneven.")
                    }
                }
            }
            HStack {
                Text(editor.sizesSummary)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if !editor.resultingSizes.isEmpty {
                    DisclosureLink("Show all", isExpanded: $showsAll)
                }
            }
            if showsAll && !editor.resultingSizes.isEmpty { allSizes }
            extraSizes
            if let warning = editor.wideSizeWarning { Caption(warning, color: Theme.warning) }
        }
        .onChange(of: editor.resultingSizes.isEmpty) { _, isEmpty in
            if isEmpty { showsAll = false }
        }
    }

    @ViewBuilder private var pickers: some View {
        picker("Smallest", selection: $editor.smallest)
        picker("Largest", selection: $editor.largest)
    }

    private func picker(_ title: String, selection: Binding<PixelSize?>) -> some View {
        Picker(title, selection: selection) {
            if selection.wrappedValue == nil {
                Text("None").tag(PixelSize?.none)
            }
            ForEach(editor.candidateSizes, id: \.self) { size in
                Text(size.displayText(native: editor.nativeSize)).tag(PixelSize?.some(size))
            }
        }
        .fixedSize()
    }

    private var allSizes: some View {
        BoundedList(maxHeight: 130) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(editor.resultingSizes, id: \.self) { size in
                    Text(size.displayText(native: editor.nativeSize))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    private var extraSizes: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledTextField(label: "Extra sizes", prompt: "2560x1080, 1600x1000", text: $editor.extraSizesText)
            if let error = editor.extraSizesError { Caption(error, color: Theme.danger) }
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
