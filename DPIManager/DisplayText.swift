import Foundation

/// The wording the window uses for models' values, kept out of the views so it can be tested.

extension PixelSize {
    /// `1600×900 · 1.20 px/pt`, `1296×729 · 1.48 px/pt · odd`, or `1296×729` when `native` is nil.
    /// Uses the limiting axis (smallest native pixels per point) for both `px/pt` and `scalesEvenly(on:)`.
    func displayText(native: PixelSize?) -> String {
        guard let native, let axis = limitingAxis(against: native) else { return displayText }
        let sharpness = String(format: "%.2f px/pt", Double(axis.native) / Double(axis.looksLike))
        return scalesEvenly(on: native) ? "\(displayText) · \(sharpness)" : "\(displayText) · \(sharpness) · odd"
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
    /// "1 size", "5 sizes".
    func counted(_ noun: String) -> String {
        "\(self) \(noun)\(self == 1 ? "" : "s")"
    }
}

extension DisplayMode {
    /// `1600×900 · 3200×1800 px · 60 Hz · HiDPI · default · in use`, with each mark as it applies.
    func listLine(current: DisplayMode?) -> String {
        [
            pointSize.displayText,
            "\(pixelSize.displayText) px",
            refreshRateText,
            isHiDPI ? "HiDPI" : nil,
            isNative ? "native" : nil,
            isDefault ? "default" : nil,
            isUsableForDesktop ? nil : "not for desktop",
            current.map(isSameMode) == true ? "in use" : nil,
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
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
    /// "Native 1920×1080 · 60 Hz", as far as it's known.
    var modeLine: String {
        [nativeSize.map { "Native \($0.displayText)" }, currentMode?.refreshRateText]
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

    /// "Keep 1680×945? Reverting in 15 s", or "Keep 1680×945 on PM161Q J? Reverting in 15 s"
    /// when `displayName` is set; clamped at 0 s once the deadline passes.
    static func revertPrompt(size: PixelSize, displayName: String? = nil, secondsLeft: Int) -> String {
        let target = displayName.map { "\(size.displayText) on \($0)" } ?? size.displayText
        return "Keep \(target)? Reverting in \(max(0, secondsLeft)) s"
    }
}

extension SharpSizeRow {
    static let notOfferedText = "Installed, but macOS doesn't offer this size sharp on this monitor. If you just installed it, replug the monitor."
}

extension SharpSizes {
    static let heading = "Choose a sharp size"
    static let subtitle = "Sizes macOS offers this monitor right now. Click one to use it."
    static let emptyText = "No sharp sizes yet. Add sizes below and install them."
    static let mirroredText = "Switching sizes is off while this display mirrors another."

    /// "Show odd sizes (2)" when odd rows are hidden, "Hide odd sizes" when revealed,
    /// or nil when there are no odd rows to toggle.
    var oddSizesToggleText: String? {
        if hiddenOddCount > 0 { return "Show odd sizes (\(hiddenOddCount))" }
        return hasToggleableOdd ? "Hide odd sizes" : nil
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

extension SizeChecklistRow {
    /// The row's secondary status text: the tag, "in use", or both separated by " · "; nil for neither.
    var tagText: String? {
        let base: String? = switch tag {
        case .none: nil
        case .ownedByMacOS: "macOS offers this size itself"
        case .availableNow: "available now"
        case .willBeRemoved: "available now, will be removed"
        }
        let parts = [base, isInUse ? "in use" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension SizeChecklist {
    static let sharpnessCaption = "px/pt is native pixels per point: higher is sharper text and a bigger interface."
    static let showHiddenOddLabel = "Show them"

    /// "Installing removes 34 odd sizes available now.", or nil when none are hidden.
    var hiddenOddLine: String? {
        guard hiddenRemovedOddCount > 0 else { return nil }
        return "Installing removes \(hiddenRemovedOddCount.counted("odd size")) available now."
    }
}

extension ProfileEditor {
    static let sectionHeading = "Add sharp sizes"
    static let sectionSubtitle = "Install an override to offer sizes that aren't in the list above."
    static let showOddSizesLabel = "Show odd sizes"
    static let showOddSizesCaption = "Less uniform: thin lines can look slightly uneven."
    static let customSizesLabel = "Custom sizes"
    static let customSizesPrompt = "2560x1080, 1600x1000"
    static let customSizesCaption = "Sizes of any shape. Each one adds a checked row."
}
