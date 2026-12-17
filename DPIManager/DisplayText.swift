import Foundation

/// The wording the window uses for models' values, kept out of the views so it can be tested.

extension PixelSize {
    /// `1600×900 · 1.20 px/pt · even`, `1296×729 · 1.48 px/pt`, or `1296×729` when `native` is nil.
    /// Uses the limiting axis (smallest native pixels per point) for both `px/pt` and `scalesEvenly(on:)`.
    func displayText(native: PixelSize?) -> String {
        guard let native, let axis = limitingAxis(against: native) else { return displayText }
        let sharpness = String(format: "%.2f px/pt", Double(axis.native) / Double(axis.looksLike))
        return scalesEvenly(on: native) ? "\(displayText) · \(sharpness) · even" : "\(displayText) · \(sharpness)"
    }
}

extension DisplayOverride.Variant {
    /// "2× (sharp)", "1× (same size, not sharp)", or the scale with its flag words in hex.
    var label: String {
        switch (scale, flags) {
        case (2, []): return "2× (sharp)"
        case (1, []): return "1× (same size, not sharp)"
        default: return scaleText
        }
    }

    /// "2×", or "2× with flags 0x9 0x200000" when there are flag words.
    var scaleText: String {
        flags.isEmpty ? "\(scale)×" : "\(scale)× with flags " + flags.map { HexValue($0).description }.joined(separator: " ")
    }
}

extension Int {
    /// "1 size", "21 sizes".
    func counted(_ noun: String) -> String {
        "\(self) \(noun)\(self == 1 ? "" : "s")"
    }
}

extension DisplayMode {
    /// "1600×900 HiDPI · 60 Hz", without the rate when the mode doesn't report one.
    var displayText: String {
        text(size: pointSize.displayText, rateSeparator: " · ")
    }
}

extension AppModel.SavedStatus {
    var headerText: String {
        switch self {
        case .notInstalled: return "No override installed"
        case .current: return "Installed override matches your saved settings"
        case .differs: return "Installed override differs from your saved settings"
        case .unmanaged: return "Override installed, but no settings are saved for this monitor"
        case .error(let message): return "Couldn't check the installed override: \(message)"
        }
    }

    /// The sidebar's status symbol; none when nothing is installed.
    var symbolName: String? {
        switch self {
        case .notInstalled: return nil
        case .current: return "checkmark.circle.fill"
        case .differs, .unmanaged, .error: return "exclamationmark.circle.fill"
        }
    }

    /// Current is the only good news; the symbol is drawn in the accent color, the others as a warning.
    var isCurrent: Bool { self == .current }
}

extension Display {
    /// "Native 1920×1080 · Now 1600×900 HiDPI · 60 Hz", as far as it's known.
    var modeLine: String {
        [nativeSize.map { "Native \($0.displayText)" }, currentMode.map { "Now \($0.displayText)" }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

extension AppModel {
    /// The sidebar row's second line: "edited", "main display", or both; empty for neither.
    func tags(for display: Display) -> String {
        [editor(for: display)?.isDirty == true ? "edited" : nil, display.isMain ? "main display" : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

extension ProfileEditor.DefaultSize {
    var label: String {
        switch self {
        case .automatic: return "Let macOS decide"
        case .size(let size): return size.displayText
        case .keep: return "Keep the current setting"
        }
    }
}

extension ProfileEditor {
    /// "21 sizes: 1280×720 … 1920×1080".
    var sizesSummary: String {
        let sizes = resultingSizes
        let byDimension: (PixelSize, PixelSize) -> Bool = { ($0.width, $0.height) < ($1.width, $1.height) }
        guard let smallest = sizes.min(by: byDimension), let largest = sizes.max(by: byDimension) else { return "No sizes" }
        if sizes.count == 1 { return "1 size: \(smallest.displayText)" }
        return "\(sizes.count.counted("size")): \(smallest.displayText) … \(largest.displayText)"
    }
}
