import SwiftUI

/// The window's design tokens and the few styles shared by its views.
enum Theme {
    static let accent          = Color(red: 10/255, green: 132/255, blue: 255/255) // macOS system blue
    static let warning         = Color(red: 255/255, green: 159/255, blue: 10/255)
    static let danger          = Color(red: 255/255, green: 105/255, blue: 97/255)
    static let mainBackground  = Color(red: 28/255, green: 28/255, blue: 32/255)
    static let surface         = Color(red: 38/255, green: 38/255, blue: 44/255)
    static let surfaceElevated = Color(red: 46/255, green: 46/255, blue: 52/255)
    static let hairline        = Color.white.opacity(0.08)
    static let textPrimary     = Color.white.opacity(0.92)
    static let textSecondary   = Color.white.opacity(0.58)
    static let textTertiary    = Color.white.opacity(0.36)
}

/// A hairline rule across the available width.
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 0.5)
    }
}

/// Small uppercase heading above a group of controls.
struct SectionLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.9)
            .foregroundStyle(Theme.textTertiary)
    }
}

/// One-line explanation under a control.
struct Caption: View {
    let text: String
    let color: Color

    init(_ text: String, color: Color = Theme.textTertiary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A text button that opens or closes what follows it: "Details ▸" / "Details ▾".
struct DisclosureLink: View {
    let title: String
    @Binding var isExpanded: Bool

    init(_ title: String, isExpanded: Binding<Bool>) {
        self.title = title
        _isExpanded = isExpanded
    }

    var body: some View {
        Button("\(title) \(isExpanded ? "▾" : "▸")") { isExpanded.toggle() }
            .buttonStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.accent)
    }
}

/// Scrolling content of bounded height, in a card.
struct BoundedList<Content: View>: View {
    var maxHeight: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .frame(maxHeight: maxHeight)
        .card()
    }
}

/// A label and a plain text field on a card. `onCommit` runs when Return is pressed and when
/// the field loses focus.
struct LabeledTextField: View {
    let label: String
    let prompt: String
    @Binding var text: String
    var width: CGFloat?
    var onCommit: () -> Void = {}
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
            TextField(prompt, text: $text)
                .focused($isFocused)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(width: width)
                .card()
                .onSubmit(onCommit)
                .onChange(of: isFocused) { _, focused in
                    if !focused { onCommit() }
                }
        }
    }
}

extension View {
    /// A rounded, hairline-bordered background in `fill`.
    func card(_ fill: Color = Theme.surface, cornerRadius: CGFloat = 7) -> some View {
        background(RoundedRectangle(cornerRadius: cornerRadius).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(Theme.hairline, lineWidth: 0.5))
    }
}

/// The window's push buttons: filled with the accent when primary, a quiet card otherwise.
struct PanelButtonStyle: ButtonStyle {
    var isPrimary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: isPrimary ? .semibold : .medium))
            .foregroundStyle(isPrimary ? Color.white : Theme.textPrimary)
            .padding(.vertical, 8)
            .padding(.horizontal, 16)
            .background {
                RoundedRectangle(cornerRadius: 8).fill(isPrimary ? Theme.accent : Theme.surfaceElevated)
            }
            .overlay {
                if !isPrimary { RoundedRectangle(cornerRadius: 8).stroke(Theme.hairline, lineWidth: 0.5) }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
    }
}
