import SwiftUI

/// The override status as a symbol: accent when current, a warning otherwise. Nothing when not installed.
struct StatusSymbol: View {
    let status: AppModel.SavedStatus
    var isOnAccent = false

    var body: some View {
        if let symbol = status.symbolName {
            Image(systemName: symbol)
                .foregroundStyle(isOnAccent ? Color.white : (status.isCurrent ? Theme.accent : Theme.warning))
                .help(status.headerText)
                .accessibilityLabel(status.headerText)
        }
    }
}
