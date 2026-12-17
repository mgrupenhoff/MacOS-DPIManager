import SwiftUI

/// Odd-size toggle, custom sizes, native size and the entries written per size.
/// Collapsed, but opened when the native size is unknown.
struct AdvancedSection: View {
    @Bindable var editor: ProfileEditor
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup("Advanced", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 18) {
                if editor.checklist.hasOdd { oddSizes }
                customSizes
                nativeSize
                entries
            }
            .padding(.top, 10)
        }
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(Theme.textPrimary)
        .onAppear {
            if editor.needsNativeSize { isExpanded = true }
        }
        .onChange(of: editor.needsNativeSize) { _, needs in
            if needs { isExpanded = true }
        }
    }

    private var oddSizes: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(ProfileEditor.showOddSizesLabel, isOn: $editor.showsOddSizes)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textPrimary)
            Caption(ProfileEditor.showOddSizesCaption)
        }
    }

    private var customSizes: some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledTextField(
                label: ProfileEditor.customSizesLabel,
                prompt: ProfileEditor.customSizesPrompt,
                text: $editor.customSizesText
            )
            if let error = editor.customSizesError { Caption(error, color: Theme.danger) }
            Caption(ProfileEditor.customSizesCaption)
        }
    }

    private var nativeSize: some View {
        VStack(alignment: .leading, spacing: 5) {
            if editor.needsNativeSize {
                Caption("The native resolution couldn't be detected. Enter it to continue.", color: Theme.warning)
            }
            HStack {
                LabeledTextField(label: "Native size", prompt: "1920x1080", text: $editor.nativeSizeText,
                                 width: 120, onCommit: editor.commitNativeSize)
                Button("Reset to detected", action: editor.resetNativeSize)
                    .disabled(!editor.canResetNativeSize)
            }
            if let error = editor.nativeSizeError { Caption(error, color: Theme.danger) }
            Caption("The monitor's physical pixels. macOS uses them to offer HiDPI sizes of the right shape.")
        }
    }

    private var entries: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Entries per size")
            ForEach(ProfileEditor.variantOptions, id: \.variant) { option in
                VStack(alignment: .leading, spacing: 3) {
                    Toggle(option.label, isOn: variantBinding(for: option.variant))
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textPrimary)
                        .disabled(!editor.canToggleVariant(option.variant))
                    Caption(option.caption)
                }
            }
            if !editor.otherVariants.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(editor.otherVariants.enumerated()), id: \.offset) { _, variant in
                        Text(variant.label)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Caption("Other entries can only be changed in config.json.")
                }
                .padding(.top, 2)
            }
        }
    }

    private func variantBinding(for variant: DisplayOverride.Variant) -> Binding<Bool> {
        Binding(
            get: { editor.hasVariant(variant) },
            set: { editor.setVariant(variant, included: $0) }
        )
    }
}
