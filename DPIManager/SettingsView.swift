import SwiftUI

/// The Settings window: font smoothing, which is Mac-wide and unrelated to overrides.
struct SettingsView: View {
    @State private var selection = FontSmoothing.system
    /// The stored number, which may be one no choice has; choosing System then still applies.
    @State private var stored: Int?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("Font smoothing")
            Picker("Font smoothing", selection: $selection) {
                ForEach(FontSmoothing.allCases, id: \.self) { Text($0.label) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Caption("Controls how macOS renders text. \"System\" removes the setting. Log out and back in to apply a change.")
            HStack {
                Button("Apply") { apply() }
                    .buttonStyle(PanelButtonStyle(isPrimary: true))
                    .disabled(selection.value == stored)
                if let message { Caption(message, color: Theme.textSecondary) }
            }
        }
        .padding(22)
        .frame(width: 420)
        .background(Theme.mainBackground)
        .preferredColorScheme(.dark)
        .task {
            stored = await FontSmoothing.storedValue()
            selection = FontSmoothing(value: stored)
        }
    }

    private func apply() {
        let chosen = selection
        Task {
            if await chosen.apply() {
                stored = chosen.value
                message = "Set to \(chosen.label). Log out and back in to apply."
            } else {
                message = "Couldn't change font smoothing."
            }
        }
    }
}
