import Foundation

/// The wording the window uses for models' values, kept out of the views so it can be tested.

extension PixelSize {
    /// `1600×900 · 1.20 px/pt`, `1296×729 · 1.48 px/pt · odd`, `800×600 · 1.80 px/pt · different shape`,
    /// or `1296×729` when `native` is nil. Uses the limiting axis (smallest native pixels per point) for
    /// both `px/pt` and `scalesEvenly(on:)`; a size more than 1% off the panel's shape is marked for that instead.
    func displayText(native: PixelSize?) -> String {
        guard let native, let axis = limitingAxis(against: native) else { return displayText }
        let sharpness = String(format: "%.2f px/pt", Double(axis.native) / Double(axis.looksLike))
        let mark: String? = if !matchesAspectRatio(of: native) { "different shape" }
                            else if !scalesEvenly(on: native) { "odd" }
                            else { nil }
        return [displayText, sharpness, mark].compactMap { $0 }.joined(separator: " · ")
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

extension DisplayMode {
    /// The in-use row for a mode that isn't sharp: "1680×1050 · low resolution · different shape",
    /// or "1920×1080 · not Retina" for the native size at 1×.
    func unsharpLabel(native: PixelSize?) -> String {
        let isOffShape = native.map { !pointSize.matchesAspectRatio(of: $0) } ?? false
        return [pointSize.displayText, pixelSize == native ? "not Retina" : "low resolution",
                isOffShape ? "different shape" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    /// Why the in-use mode that isn't sharp looks worse, followed by `nextStep` when there is one.
    func unsharpExplanation(native: PixelSize?, nextStep: String?) -> String {
        let why: String
        if let native, pixelSize != native {
            why = "Blurry: drawn at 1× and \(pixelSize.width < native.width ? "stretched" : "scaled") to fit."
        } else {
            why = "Not Retina: text and lines are drawn without Retina detail."
        }
        return [why, nextStep].compactMap { $0 }.joined(separator: " ")
    }
}

extension SharpSizeRow {
    /// Why an installed size has no mode: macOS hasn't reloaded the override yet, or refuses the size.
    static func notOfferedText(awaitingReplug: Bool) -> String {
        awaitingReplug ? "Installed. Replug the monitor to load it."
                       : "Installed, but macOS doesn't offer this size sharp on this monitor."
    }
}

extension SharpSizes {
    /// What to do instead of the unsharp mode in use, given what the list can offer: a size to
    /// click, odd sizes to reveal, or (external displays only) sizes to install. Nil for none.
    func unsharpNextStep(isBuiltin: Bool) -> String? {
        if rows.contains(where: { $0.mode != nil && !$0.isCurrent }) { return "Pick a sharp size below." }
        if hiddenOddCount > 0 { return "Show odd sizes below to pick one." }
        return isBuiltin ? nil : "Add sharp sizes below and install them."
    }

    static let heading = "Choose a sharp size"
    static let subtitle = "Sizes macOS offers this monitor right now. Click one to use it."
    static let emptyText = "No sharp sizes yet. Add sizes below and install them."
    static let mirroredText = "Switching sizes is off while this display mirrors another."

    /// "Show odd sizes (2)" when odd rows are hidden, "Hide odd sizes" when revealed,
    /// or nil when there are no odd rows to toggle.
    var oddSizesToggleText: String? {
        oddSizesToggleLabel(hidden: hiddenOddCount, canToggle: hasToggleableOdd)
    }
}

/// "Show odd sizes (2)" while some are hidden, "Hide odd sizes" once shown, nil with none to toggle.
func oddSizesToggleLabel(hidden: Int, canToggle: Bool) -> String? {
    if hidden > 0 { return "Show odd sizes (\(hidden))" }
    return canToggle ? "Hide odd sizes" : nil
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
        case .tooLarge(measured: true): "too large for this Mac to draw sharp"
        case .tooLarge(measured: false): "may be too large for base M1 and M2 Macs"
        }
        let parts = [base, isInUse ? "in use" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension SizeChecklist {
    static let sharpnessCaption = "px/pt is native pixels per point: higher is sharper text and a bigger interface. Odd sizes scale unevenly, so thin lines can look slightly uneven."

    var oddSizesToggleText: String? {
        oddSizesToggleLabel(hidden: hiddenOddCount, canToggle: hasOdd)
    }

    /// "Installing removes 34 odd sizes available now.", or nil when none are hidden.
    var hiddenOddLine: String? {
        guard hiddenRemovedOddCount > 0 else { return nil }
        return "Installing removes \(hiddenRemovedOddCount.counted("odd size")) available now."
    }
}

extension ProfileEditor {
    static let sectionHeading = "Add sharp sizes"
    static let sectionSubtitle = "Install an override to offer sizes that aren't in the list above."
    static let customSizesLabel = "Custom sizes"
    static let customSizesPrompt = "2560x1080, 1600x1000"
    static let customSizesCaption = "Sizes of any shape. Each one adds a checked row."
}
