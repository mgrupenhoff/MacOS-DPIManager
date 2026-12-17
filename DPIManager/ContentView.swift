import SwiftUI

/// The window: the display list beside the selected display's profile.
struct ContentView: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            DisplaySidebar(model: model)
            Rectangle().fill(Theme.hairline).frame(width: 0.5)
            if let display = model.selectedDisplay {
                ProfilePanel(model: model, display: display)
                    .id(display.id)
            } else {
                Text("No displays detected")
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.mainBackground)
            }
        }
        .background(Theme.mainBackground)
        .sheet(item: $model.lastInstall) { InstallResultSheet(result: $0) }
        .preferredColorScheme(.dark)
    }
}
