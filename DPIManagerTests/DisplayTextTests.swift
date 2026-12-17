import Foundation
import Testing
@testable import DPIManager

@MainActor
struct DisplayTextTests {
    private nonisolated static func size(_ width: UInt32, _ height: UInt32) -> PixelSize {
        PixelSize(width: width, height: height)
    }

    @Test(arguments: [
        (DisplayOverride.Variant(scale: 2, flags: []), "2× (sharp)"),
        (DisplayOverride.Variant(scale: 1, flags: []), "1× (same size, not sharp)"),
        (DisplayOverride.Variant(scale: 2, flags: [0x9, 0x200000]), "2× with flags 0x9 0x200000"),
        (DisplayOverride.Variant(scale: 2, flags: [0x4, 0x800000]), "2× with flags 0x4 0x800000"),
        (DisplayOverride.Variant(scale: 3, flags: []), "3×"),
        (DisplayOverride.Variant(scale: 1, flags: [0xff]), "1× with flags 0xff"),
    ])
    func variantLabels(variant: DisplayOverride.Variant, label: String) {
        #expect(variant.label == label)
    }

    @Test func variantOptionsWording() {
        let options = ProfileEditor.variantOptions
        #expect(options.map(\.label) == [
            "2× (sharp)",
            "1× (same size, not sharp)",
            "2× with flags 0x9 0x200000",
        ])
        #expect(options.map(\.caption) == [
            "Draws each size at double resolution and scales it to the panel. This is the HiDPI mode.",
            "Also offers each size drawn at its own resolution: blurrier, lighter on the GPU.",
            "Written by some other display tools. What these flags change hasn't been verified.",
        ])
    }

    @Test func allModesLine() {
        let native = Self.size(1920, 1080)
        let hiDPI = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800),
                                refreshRate: 60, isDefault: true)
        #expect(hiDPI.listLine(current: hiDPI)
                == "1600×900 · 3200×1800 px · 60 Hz · HiDPI · default · in use")

        let nativeOneX = DisplayMode(pointSize: native, pixelSize: native, refreshRate: 60, isNative: true)
        #expect(nativeOneX.listLine(current: hiDPI)
                == "1920×1080 · 1920×1080 px · 60 Hz · native")

        let unusable = DisplayMode(pointSize: native, pixelSize: Self.size(3840, 2160),
                                   refreshRate: 60, isUsableForDesktop: false)
        #expect(unusable.listLine(current: hiDPI)
                == "1920×1080 · 3840×2160 px · 60 Hz · HiDPI · not for desktop")

        let noRate = DisplayMode(pointSize: native, pixelSize: native, refreshRate: 0, isNative: true)
        #expect(noRate.listLine(current: nil) == "1920×1080 · 1920×1080 px · native")

        // When both modes have ioDisplayModeID, only the exact ID is marked in use.
        let id5994 = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800),
                                 refreshRate: 59.94, ioDisplayModeID: 10)
        let id60 = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800),
                               refreshRate: 60.0, ioDisplayModeID: 11)
        #expect(id5994.listLine(current: id5994) == "1600×900 · 3200×1800 px · 60 Hz · HiDPI · in use")
        #expect(id60.listLine(current: id5994) == "1600×900 · 3200×1800 px · 60 Hz · HiDPI")
    }

    @Test func isSameModeComparesIDsWhenBothPresentElseValues() {
        let base = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800),
                               refreshRate: 60, isDefault: true)
        let roundedAndFlagged = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800),
                                            refreshRate: 59.94, isNative: true, isUsableForDesktop: false)
        let otherRate = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800), refreshRate: 50)
        let oneX = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(1600, 900), refreshRate: 60)
        let otherSize = DisplayMode(pointSize: Self.size(1440, 810), pixelSize: Self.size(2880, 1620), refreshRate: 60)

        #expect(base.isSameMode(as: roundedAndFlagged))
        #expect(!base.isSameMode(as: otherRate))
        #expect(!base.isSameMode(as: oneX))
        #expect(!base.isSameMode(as: otherSize))

        let id10 = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800),
                               refreshRate: 59.94, ioDisplayModeID: 10)
        let id10Again = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800),
                                    refreshRate: 59.94, isDefault: true, ioDisplayModeID: 10)
        let id11 = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800),
                               refreshRate: 60.0, ioDisplayModeID: 11)
        #expect(id10.isSameMode(as: id10Again))
        #expect(!id10.isSameMode(as: id11))
        // Nil on either side falls back to value comparison.
        #expect(id10.isSameMode(as: base))
        #expect(base.isSameMode(as: id11))
    }

    @Test func statusWordingSymbolsAndTooltips() {
        typealias Status = AppModel.SavedStatus
        let expected: [(Status, String, String?)] = [
            (.notInstalled, "No override installed", nil),
            (.current, "Installed override matches your saved settings", "checkmark.circle.fill"),
            (.differs, "Installed override differs from your saved settings", "exclamationmark.circle.fill"),
            (.unmanaged, "Override installed, but no settings are saved for this monitor", "exclamationmark.circle.fill"),
            (.error("bad plist"), "Couldn't check the installed override: bad plist", "exclamationmark.circle.fill"),
        ]
        for (status, text, symbol) in expected {
            #expect(status.headerText == text)
            #expect(status.symbolName == symbol)
            #expect(status.isCurrent == (status == .current))
        }
    }

    @Test(arguments: [
        (size(960, 540), "960×540 · 2.00 px/pt"),
        (size(1280, 720), "1280×720 · 1.50 px/pt"),
        (size(1296, 729), "1296×729 · 1.48 px/pt · odd"),
        (size(1440, 810), "1440×810 · 1.33 px/pt"),
        (size(1536, 864), "1536×864 · 1.25 px/pt · odd"),
        (size(1600, 900), "1600×900 · 1.20 px/pt"),
        (size(1680, 945), "1680×945 · 1.14 px/pt"),
        (size(1920, 1080), "1920×1080 · 1.00 px/pt"),
    ])
    func sharpnessAnnotationsFor1080p(looksLike: PixelSize, expected: String) {
        #expect(looksLike.displayText(native: Self.size(1920, 1080)) == expected)
    }

    @Test func sharpnessAnnotationEdgeCases() {
        let native = Self.size(1920, 1080)
        // Unknown native size gives the bare size.
        #expect(Self.size(1296, 729).displayText(native: nil) == "1296×729")
        // Limiting axis is height (1080/1000 = 1.08 < 1920/1600 = 1.20); 16:10 on a 16:9 panel.
        #expect(Self.size(1600, 1000).displayText(native: native) == "1600×1000 · 1.08 px/pt · different shape")
        // Within 1% of the shape: judged as odd or even, not as a different shape.
        #expect(Self.size(1366, 768).displayText(native: native) == "1366×768 · 1.41 px/pt · odd")
        // Limiting axis is width (1920/2560 = 0.75 < 1080/1080 = 1.00); ultrawide on a 16:9 panel.
        #expect(Self.size(2560, 1080).displayText(native: native) == "2560×1080 · 0.75 px/pt · different shape")
    }

    @Test func unsharpCurrentModeWording() {
        let native = Self.size(1920, 1080)
        let lowRes = DisplayMode(pointSize: Self.size(1680, 1050), pixelSize: Self.size(1680, 1050), refreshRate: 60)
        #expect(lowRes.unsharpLabel(native: native) == "1680×1050 · low resolution · different shape")
        #expect(lowRes.unsharpExplanation(native: native, nextStep: "Pick a sharp size below.")
                == "Blurry: drawn at 1× and stretched to fit. Pick a sharp size below.")
        #expect(lowRes.unsharpExplanation(native: native, nextStep: nil) == "Blurry: drawn at 1× and stretched to fit.")

        let oneXNative = DisplayMode(pointSize: native, pixelSize: native, refreshRate: 60)
        #expect(oneXNative.unsharpLabel(native: native) == "1920×1080 · not Retina")
        #expect(oneXNative.unsharpExplanation(native: native, nextStep: nil)
                == "Not Retina: text and lines are drawn without Retina detail.")

        let lowRes720 = DisplayMode(pointSize: Self.size(1280, 720), pixelSize: Self.size(1280, 720), refreshRate: 60)
        #expect(lowRes720.unsharpLabel(native: native) == "1280×720 · low resolution")
    }

    @Test func defaultSizeLabels() {
        #expect(ProfileEditor.DefaultSize.automatic.label == "Let macOS decide")
        #expect(ProfileEditor.DefaultSize.size(Self.size(1600, 900)).label == "1600×900")
        #expect(ProfileEditor.DefaultSize.keep(6.46).label == "Keep the current setting")
    }

    private static func display(native: PixelSize?, current: DisplayMode? = nil, main: Bool = false) -> Display {
        Display(id: 1, vendorID: 0x472, productID: 0xEAA, name: "Acer",
                nativeSize: native, isBuiltin: false, isMain: main, currentMode: current, physicalWidthMM: 344)
    }

    @Test func checklistRowTagsAndHiddenOddLine() {
        func row(_ tag: SizeChecklistRow.Tag, inUse: Bool = false) -> SizeChecklistRow {
            SizeChecklistRow(size: Self.size(1600, 900), isChecked: true, isLocked: tag == .ownedByMacOS,
                             isOdd: false, isInUse: inUse, tag: tag)
        }
        #expect(row(.none).tagText == nil)
        #expect(row(.ownedByMacOS).tagText == "macOS offers this size itself")
        #expect(row(.availableNow).tagText == "available now")
        #expect(row(.willBeRemoved).tagText == "available now, will be removed")
        #expect(row(.tooLarge(measured: true)).tagText == "too large for this Mac to draw sharp")
        #expect(row(.tooLarge(measured: false)).tagText == "may be too large for base M1 and M2 Macs")

        #expect(row(.none, inUse: true).tagText == "in use")
        #expect(row(.ownedByMacOS, inUse: true).tagText == "macOS offers this size itself · in use")
        #expect(row(.availableNow, inUse: true).tagText == "available now · in use")
        #expect(row(.willBeRemoved, inUse: true).tagText == "available now, will be removed · in use")

        #expect(SizeChecklist(rows: [], hiddenRemovedOddCount: 0, hasOdd: false).hiddenOddLine == nil)
        #expect(SizeChecklist(rows: [], hiddenRemovedOddCount: 1, hasOdd: true).hiddenOddLine
                == "Installing removes 1 odd size available now.")
        #expect(SizeChecklist(rows: [], hiddenRemovedOddCount: 34, hasOdd: true).hiddenOddLine
                == "Installing removes 34 odd sizes available now.")
        #expect(SizeChecklist.sharpnessCaption
                == "px/pt is native pixels per point: higher is sharper text and a bigger interface. Odd sizes scale unevenly, so thin lines can look slightly uneven.")
        #expect(SizeChecklist(rows: [], hiddenRemovedOddCount: 1, hasOdd: true, hiddenOddCount: 3).oddSizesToggleText
                == "Show odd sizes (3)")
        #expect(SizeChecklist(rows: [], hiddenRemovedOddCount: 0, hasOdd: true).oddSizesToggleText == "Hide odd sizes")
        #expect(SizeChecklist(rows: [], hiddenRemovedOddCount: 0, hasOdd: false).oddSizesToggleText == nil)
    }

    @Test func checklistAdvancedWording() {
        #expect(ProfileEditor.customSizesLabel == "Custom sizes")
        #expect(ProfileEditor.customSizesPrompt == "2560x1080, 1600x1000")
        #expect(ProfileEditor.customSizesCaption == "Sizes of any shape. Each one adds a checked row.")
    }

    @Test func modeLineWithoutNow() {
        let mode = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800), refreshRate: 60)
        let fractional = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800), refreshRate: 59.94)
        let noRate = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800), refreshRate: 0)
        #expect(Self.display(native: Self.size(1920, 1080), current: mode).modeLine == "Native 1920×1080 · 60 Hz")
        #expect(Self.display(native: Self.size(1920, 1080), current: fractional).modeLine == "Native 1920×1080 · 60 Hz")
        #expect(Self.display(native: Self.size(1920, 1080), current: noRate).modeLine == "Native 1920×1080")
        #expect(Self.display(native: Self.size(1920, 1080)).modeLine == "Native 1920×1080")
        #expect(Self.display(native: nil, current: mode).modeLine == "60 Hz")
        #expect(Self.display(native: nil, current: nil).modeLine == "")
    }

    @Test func modeDescriptionKeepsItsFormat() {
        let mode = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800), refreshRate: 59.94)
        #expect(mode.description == "1600x900 HiDPI 60 Hz")
    }

    @Test func sidebarTags() {
        let setup = AppModel(environment: .init(configURL: URL(fileURLWithPath: "/nonexistent/config.json"),
                                                root: URL(fileURLWithPath: "/nonexistent"),
                                                displays: { [Self.display(native: Self.size(1920, 1080), main: true)] },
                                                displayResolutionEnabled: { true },
                                                runner: { _ in throw CocoaError(.fileNoSuchFile) }))
        setup.refresh()
        let display = setup.displays[0]
        #expect(setup.tags(for: display) == "main display")
        setup.editor(for: display)?.setChecked(Self.size(1200, 675), true)
        #expect(setup.tags(for: display) == "edited · main display")
        let other = Self.display(native: Self.size(1920, 1080))
        #expect(setup.tags(for: other) == "edited")
    }

    @Test func revertPromptCountsDown() {
        let size = Self.size(1680, 945)
        #expect(AppModel.revertPrompt(size: size, displayName: nil, secondsLeft: 15) == "Keep 1680×945? Reverting in 15 s")
        #expect(AppModel.revertPrompt(size: size, displayName: nil, secondsLeft: 1) == "Keep 1680×945? Reverting in 1 s")
        #expect(AppModel.revertPrompt(size: size, displayName: nil, secondsLeft: -2) == "Keep 1680×945? Reverting in 0 s")
        #expect(AppModel.revertPrompt(size: size, displayName: "PM161Q J", secondsLeft: 15)
                == "Keep 1680×945 on PM161Q J? Reverting in 15 s")
        #expect(AppModel.revertPrompt(size: size, displayName: "PM161Q J", secondsLeft: 1)
                == "Keep 1680×945 on PM161Q J? Reverting in 1 s")
        #expect(AppModel.revertPrompt(size: size, displayName: "PM161Q J", secondsLeft: -2)
                == "Keep 1680×945 on PM161Q J? Reverting in 0 s")
    }

    @Test func sharpSizesWording() {
        #expect(SharpSizes.heading == "Choose a sharp size")
        #expect(SharpSizes.subtitle == "Sizes macOS offers this monitor right now. Click one to use it.")
        #expect(ProfileEditor.sectionHeading == "Add sharp sizes")
        #expect(ProfileEditor.sectionSubtitle == "Install an override to offer sizes that aren't in the list above.")
        #expect(SharpSizeRow.notOfferedText(awaitingReplug: true) == "Installed. Replug the monitor to load it.")
        #expect(SharpSizeRow.notOfferedText(awaitingReplug: false)
                == "Installed, but macOS doesn't offer this size sharp on this monitor.")
        #expect(SharpSizes.emptyText == "No sharp sizes yet. Add sizes below and install them.")
        #expect(SharpSizes.mirroredText == "Switching sizes is off while this display mirrors another.")
        #expect(SharpSizes(rows: [], hiddenOddCount: 2, hasToggleableOdd: true).oddSizesToggleText == "Show odd sizes (2)")
        #expect(SharpSizes(rows: [], hiddenOddCount: 1, hasToggleableOdd: true).oddSizesToggleText == "Show odd sizes (1)")
        #expect(SharpSizes(rows: [], hiddenOddCount: 0, hasToggleableOdd: true).oddSizesToggleText == "Hide odd sizes")
        #expect(SharpSizes(rows: [], hiddenOddCount: 0, hasToggleableOdd: false).oddSizesToggleText == nil)
    }

    @Test func displayModeErrorWording() {
        #expect(DisplayModeError.notAvailable.localizedDescription
                == "That size is no longer available on this display.")
        #expect(DisplayModeError.failed(-1).localizedDescription
                == "macOS couldn't switch the display mode (error -1).")
    }
}
