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

    @Test func modeText() {
        let hiDPI = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800), refreshRate: 59.94)
        #expect(hiDPI.displayText == "1600×900 HiDPI · 60 Hz")
        let plain = DisplayMode(pointSize: Self.size(1920, 1080), pixelSize: Self.size(1920, 1080), refreshRate: 0)
        #expect(plain.displayText == "1920×1080")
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
        (size(960, 540), "960×540 · 2.00 px/pt · even"),
        (size(1280, 720), "1280×720 · 1.50 px/pt · even"),
        (size(1296, 729), "1296×729 · 1.48 px/pt"),
        (size(1440, 810), "1440×810 · 1.33 px/pt · even"),
        (size(1536, 864), "1536×864 · 1.25 px/pt"),
        (size(1600, 900), "1600×900 · 1.20 px/pt · even"),
        (size(1680, 945), "1680×945 · 1.14 px/pt · even"),
        (size(1920, 1080), "1920×1080 · 1.00 px/pt · even"),
    ])
    func sharpnessAnnotationsFor1080p(looksLike: PixelSize, expected: String) {
        #expect(looksLike.displayText(native: Self.size(1920, 1080)) == expected)
    }

    @Test func sharpnessAnnotationEdgeCases() {
        let native = Self.size(1920, 1080)
        // Unknown native size gives the bare size.
        #expect(Self.size(1296, 729).displayText(native: nil) == "1296×729")
        // Limiting axis is height (1080/1000 = 1.08 < 1920/1600 = 1.20); 2000/1080 = 50/27 (not even).
        #expect(Self.size(1600, 1000).displayText(native: native) == "1600×1000 · 1.08 px/pt")
        // Limiting axis is width (1920/2560 = 0.75 < 1080/1080 = 1.00); 5120/1920 = 8/3 (even).
        #expect(Self.size(2560, 1080).displayText(native: native) == "2560×1080 · 0.75 px/pt · even")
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

    @Test func sizesSummary() {
        let editor = ProfileEditor(saved: nil, display: Self.display(native: Self.size(1920, 1080)))
        #expect(editor.sizesSummary == "21 sizes: 1280×720 … 1920×1080")
        editor.smallest = Self.size(1920, 1080)
        #expect(editor.sizesSummary == "1 size: 1920×1080")
    }

    @Test func sizesSummaryWithoutSizes() {
        #expect(ProfileEditor(saved: nil, display: Self.display(native: nil)).sizesSummary == "No sizes")
    }

    @Test func sizesSummaryUsesSmallestAndLargestWithExtraSizes() {
        let editor = ProfileEditor(saved: nil, display: Self.display(native: Self.size(1920, 1080)))
        editor.extraSizesText = "2560x1080, 1600x1000"
        #expect(editor.sizesSummary == "23 sizes: 1280×720 … 2560×1080")
        editor.extraSizesText = "1600x1000"
        #expect(editor.sizesSummary == "22 sizes: 1280×720 … 1920×1080")

        let extraOnly = DisplayProfile(vendorID: 0x472, productID: 0xEAA,
                                       sizes: .init(extra: [Self.size(1600, 1000), Self.size(1600, 900)]))
        let extraEditor = ProfileEditor(saved: extraOnly, display: Self.display(native: nil))
        #expect(extraEditor.sizesSummary == "2 sizes: 1600×900 … 1600×1000")
    }

    @Test func modeLineNamesWhatIsKnown() {
        let mode = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800), refreshRate: 60)
        #expect(Self.display(native: Self.size(1920, 1080), current: mode).modeLine
                == "Native 1920×1080 · Now 1600×900 HiDPI · 60 Hz")
        #expect(Self.display(native: nil, current: mode).modeLine == "Now 1600×900 HiDPI · 60 Hz")
        #expect(Self.display(native: Self.size(1920, 1080)).modeLine == "Native 1920×1080")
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
        setup.editor(for: display)?.smallest = Self.size(1920, 1080)
        #expect(setup.tags(for: display) == "edited · main display")
        let other = Self.display(native: Self.size(1920, 1080))
        #expect(setup.tags(for: other) == "edited")
    }
}
