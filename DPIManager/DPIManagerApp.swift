import AppKit
import Combine
import SwiftUI

/// Owns the app's single `AppModel` for the process lifetime so quitting always reverts an
/// unconfirmed mode switch even if the main window has been closed.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel

    override init() {
        self.model = AppModel()
        super.init()
    }

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task.detached(priority: .utility) {
            DitheringSettingsModel.reconcileAtLaunch()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.revertSwitch()
    }
}

struct DPIManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("DPIManager", id: "main") {
            ContentView(model: delegate.model)
                .frame(minWidth: 820, idealWidth: 860, minHeight: 600, idealHeight: 640)
                .onAppear(perform: delegate.model.refresh)
                .onReceive(NotificationCenter.default
                    .publisher(for: NSApplication.didChangeScreenParametersNotification)
                    .debounce(for: .seconds(0.4), scheduler: RunLoop.main)) { _ in
                    delegate.model.refresh()
                }
                // Overrides and config.json can change outside the app, e.g. from the CLI.
                .onReceive(NotificationCenter.default
                    .publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    delegate.model.refresh()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView()
        }
    }
}
