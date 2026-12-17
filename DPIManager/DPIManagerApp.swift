import Combine
import SwiftUI

struct DPIManagerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("DPIManager", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 820, idealWidth: 860, minHeight: 600, idealHeight: 640)
                .onAppear(perform: model.refresh)
                .onReceive(NotificationCenter.default
                    .publisher(for: NSApplication.didChangeScreenParametersNotification)
                    .debounce(for: .seconds(0.4), scheduler: RunLoop.main)) { _ in
                    model.refresh()
                }
                // Overrides and config.json can change outside the app, e.g. from the CLI.
                .onReceive(NotificationCenter.default
                    .publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refresh()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView()
        }
    }
}
