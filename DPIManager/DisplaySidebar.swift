import SwiftUI

/// The list of connected displays with their override status, and the Refresh button.
struct DisplaySidebar: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            // Room for the traffic-light controls.
            Color.clear.frame(height: 32)
            displayList
            Hairline()
            Button(action: model.refresh) {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PanelButtonStyle())
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .frame(width: 224)
        .background(.ultraThinMaterial)
    }

    private var displayList: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 1) {
                if model.displays.isEmpty {
                    Text("No displays detected")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                }
                ForEach(model.displays) { display in
                    DisplayRow(model: model, display: display, isSelected: model.selectedID == display.id)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
    }
}

private struct DisplayRow: View {
    let model: AppModel
    let display: Display
    let isSelected: Bool

    var body: some View {
        Button { model.selectedID = display.id } label: {
            HStack(spacing: 9) {
                Image(systemName: display.isBuiltin ? "laptopcomputer" : "display")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white : Theme.textSecondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(display.name)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.white : Theme.textPrimary)
                        .lineLimit(1)
                    caption(display.modelIDDescription)
                    caption(model.tags(for: display))
                }
                Spacer(minLength: 0)
                StatusSymbol(status: model.savedStatus(for: display), isOnAccent: isSelected)
                    .font(.system(size: 12))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background { RoundedRectangle(cornerRadius: 6).fill(isSelected ? Theme.accent : Color.clear) }
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func caption(_ text: String) -> some View {
        if !text.isEmpty {
            Text(text)
                .font(.system(size: 10))
                .foregroundStyle(isSelected ? Color.white.opacity(0.75) : Theme.textTertiary)
                .lineLimit(1)
        }
    }
}
