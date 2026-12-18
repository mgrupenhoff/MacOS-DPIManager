import AppKit
import Foundation
import IOKit
import Observation
import ServiceManagement
import SwiftUI

/// State and actions for the Temporal dithering section of the Settings window.
@MainActor @Observable
final class DitheringSettingsModel {
    /// Everything `DitheringSettingsModel` reads from or changes on this Mac. Tests replace it with fakes.
    struct Environment {
        var configURL: URL
        var dithering: Dithering.Environment
        var agent: WatcherAgent.Environment
        var isStillcolorRunning: () -> Bool

        static var live: Environment {
            Environment(
                configURL: ProfileConfig.defaultURL,
                dithering: .live,
                agent: .live,
                isStillcolorRunning: {
                    NSWorkspace.shared.runningApplications.contains {
                        $0.bundleIdentifier == "com.makkuk.Stillcolor"
                    }
                }
            )
        }
    }

    private let environment: Environment
    private var isConfigReadable = true
    private var skippedMessage: String?

    var selection: DitheringSetting = .system
    private(set) var saved: DitheringSetting = .system
    private(set) var isSupported: Bool
    private(set) var statusLines: [String] = []
    private(set) var message: String?
    /// Off in Login Items: the section links there.
    private(set) var needsLoginItemsApproval = false

    /// Whether Apply can run: `config.json` loaded cleanly and the selection differs from what is saved.
    var canApply: Bool {
        isConfigReadable && selection != saved
    }

    init(environment: Environment = .live) {
        self.environment = environment
        self.isSupported = Dithering.isSupported(environment: environment.dithering)
    }

    /// Reads `config.json`, resets the selection to the saved value, and refreshes live status.
    func load() {
        skippedMessage = nil
        if let config = readConfig() {
            saved = config.settings.dithering
            message = nil
        }
        selection = saved
        refreshStatus()
    }

    /// Saves the chosen setting, updates all framebuffers, reconciles the LaunchAgent, and refreshes status.
    func apply() {
        guard var config = readConfig() else {
            refreshStatus()
            return
        }

        config.settings.dithering = selection
        do {
            try config.save(to: environment.configURL)
        } catch {
            message = "Couldn't save config.json: \(error.localizedDescription)"
            refreshStatus()
            return
        }
        saved = selection

        var errors: [String] = []
        let changes = Dithering.apply(enabled: selection == .system, environment: environment.dithering)
        for change in changes where change.result != KERN_SUCCESS {
            let reason = String(cString: mach_error_string(change.result))
            errors.append("Couldn't change dithering on the \(change.framebuffer.kind) display: \(reason).")
        }

        skippedMessage = nil
        do {
            let reconcileResult = try WatcherAgent(environment: environment.agent)
                .reconcile(enabled: config.hasEnabledJob)
            if case .skipped(let text) = reconcileResult {
                skippedMessage = text
            }
        } catch {
            errors.append(error.localizedDescription)
        }

        message = errors.isEmpty ? nil : errors.joined(separator: " ")
        refreshStatus()
    }

    private func readConfig() -> ProfileConfig? {
        do {
            let config = try ProfileConfig.load(from: environment.configURL)
            isConfigReadable = true
            return config
        } catch {
            isConfigReadable = false
            message = "Couldn't read config.json: \(error.localizedDescription)"
            return nil
        }
    }

    /// Refreshes live framebuffer, LaunchAgent, and Stillcolor status without changing `selection`.
    func refreshStatus() {
        let framebuffers = environment.dithering.framebuffers()
        isSupported = framebuffers.contains { $0.ditherEnabled != nil }

        var lines = [Dithering.mismatch(framebuffers, setting: saved)].compactMap { $0 }
        var needsApproval = false

        if saved == .off {
            if let skippedMessage {
                lines.append(skippedMessage)
            } else {
                switch WatcherAgent(environment: environment.agent).state() {
                case .running:
                    lines.append("Kept off in the background.")
                case .notRunning, .notInstalled:
                    lines.append("The background agent isn't running; dithering returns after a restart.")
                case .disabled:
                    needsApproval = true
                }
            }
        }

        if environment.isStillcolorRunning() {
            lines.append("Stillcolor is also running; quit one of them.")
        }

        statusLines = lines
        needsLoginItemsApproval = needsApproval
    }

    /// Reconciles the LaunchAgent against `config.json` at app launch, ignoring unreadable configs
    /// because the Settings window already reports config errors when opened.
    nonisolated static func reconcileAtLaunch(environment: Environment = .live) {
        guard let config = try? ProfileConfig.load(from: environment.configURL) else { return }
        _ = try? WatcherAgent(environment: environment.agent).reconcile(enabled: config.hasEnabledJob)
    }
}

/// The Temporal dithering section of the Settings window.
struct DitheringSettingsSection: View {
    @Bindable var model: DitheringSettingsModel

    /// The link's URL is a placeholder: the action opens Login Items through `SMAppService`.
    private static var loginItemsHint: some View {
        Text("Allow DPIManager in [Login Items](dpimanager:login-items) to keep this after a restart.")
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.textSecondary)
            .tint(Theme.accent)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { _ in
                SMAppService.openSystemSettingsLoginItems()
                return .handled
            })
    }

    static let captionText = "Your Mac flickers pixels between nearby colors to show more shades than the panel can. Some people find this causes eye strain or headaches. Off stops it; smooth gradients may show slight banding. Takes effect immediately and stays off after restarts while DPIManager runs in the background."
    static let learnMoreURL = URL(string: "https://github.com/aiaf/Stillcolor#readme")!

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("Temporal dithering")
            Picker("Temporal dithering", selection: $model.selection) {
                ForEach(DitheringSetting.allCases, id: \.self) { Text($0.label) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            VStack(alignment: .leading, spacing: 4) {
                Caption(Self.captionText)
                Link("Learn more", destination: Self.learnMoreURL)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.accent)
            }
            Button("Apply") { model.apply() }
                .buttonStyle(PanelButtonStyle(isPrimary: true))
                .disabled(!model.canApply)
            if let message = model.message {
                Caption(message, color: Theme.danger)
            }
            if model.needsLoginItemsApproval || !model.statusLines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if model.needsLoginItemsApproval {
                        Self.loginItemsHint
                    }
                    ForEach(model.statusLines, id: \.self) { line in
                        Caption(line, color: Theme.textSecondary)
                    }
                }
            }
        }
    }
}
