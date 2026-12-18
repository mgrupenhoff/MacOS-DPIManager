import AppKit
import SwiftUI

/// The Settings window: Mac-wide settings unrelated to per-display overrides.
struct SettingsView: View {
    @State private var selection = FontSmoothing.system
    /// The stored number, which may be one no choice has; choosing System then still applies.
    @State private var stored: Int?
    @State private var message: String?
    @State private var dithering = DitheringSettingsModel()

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

            if dithering.isSupported {
                Divider()
                    .padding(.vertical, 4)
                DitheringSettingsSection(model: dithering)
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(Theme.mainBackground)
        .preferredColorScheme(.dark)
        .task {
            dithering.load()
            stored = await FontSmoothing.storedValue()
            selection = FontSmoothing(value: stored)
        }
        .onReceive(NotificationCenter.default
            .publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            dithering.refreshStatus()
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
