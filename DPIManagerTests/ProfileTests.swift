import Foundation
import Testing
@testable import DPIManager

struct ProfileTests {
    private static func fixtureConfig() throws -> ProfileConfig {
        try ProfileConfig.load(from: Fixtures.url("config.json"))
    }

    private static func profile(_ json: String) throws -> DisplayProfile {
        try JSONDecoder().decode(DisplayProfile.self, from: Data(json.utf8))
    }

    private static func writeConfig(_ json: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DPIManagerTests-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        return url
    }

    @Test func acerProfileMatchesScript() throws {
        let profile = try #require(Self.fixtureConfig().profile(vendorID: 0x472, productID: 0xEAA))
        #expect(try Fixtures.parse(profile.fileContents()) == Fixtures.plist("acer.plist"))
        #expect(try profile.override().scaleResolutions.count == 123)
    }

    @Test func dellProfileMatchesScript() throws {
        let profile = try #require(Self.fixtureConfig().profile(vendorID: 0x10AC, productID: 0xA132))
        #expect(try Fixtures.parse(profile.fileContents()) == Fixtures.plist("dell.plist"))
    }

    @Test func configRoundTrips() throws {
        let config = try Self.fixtureConfig()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DPIManagerTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("config.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try config.save(to: url)
        #expect(try ProfileConfig.load(from: url) == config)
        let json = try String(contentsOf: url, encoding: .utf8)
        #expect(json.contains(#""0x472""#) && json.contains(#""1920x1080""#))
    }

    @Test func missingConfigIsEmpty() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DPIManagerTests-\(UUID().uuidString).json")
        #expect(try ProfileConfig.load(from: url).displays.isEmpty)
    }

    @Test func defaultVariantsArePlainTwoX() throws {
        let profile = try Self.profile(#"{"vendorID": "0x1", "productID": "0x2", "sizes": {"extra": ["1600x900", "1280x720"]}}"#)
        let entries = try profile.override().scaleResolutions
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { $0.count == 8 })
    }

    @Test func onlyTheNativeSizeFitsAReducedRatio() throws {
        // 1366x768 reduces to 683:384, so only the native size fits.
        let profile = try Self.profile(#"{"vendorID": "0x1", "productID": "0x2", "nativeSize": "1366x768", "sizes": {"aspectRatio": {"minWidth": 1000}}}"#)
        #expect(try profile.resolvedSizes() == [PixelSize(width: 1366, height: 768)])
    }

    @Test func emptySizesThrow() throws {
        let profile = try Self.profile(#"{"name": "Panel", "vendorID": "0x1", "productID": "0x2", "nativeSize": "1366x768", "sizes": {"aspectRatio": {"minWidth": 2000}}}"#)
        let error = try #require(throws: ProfileError.self) { try profile.override() }
        #expect(error.localizedDescription.contains("Panel"))
        guard case .noSizes = error else { Issue.record("wrong error \(error)"); return }
    }

    @Test(arguments: [#"{"scale": 0}"#, #"{"scale": 3000000}"#])
    func oversizedEntriesThrow(variant: String) throws {
        let profile = try Self.profile(#"{"vendorID": "0x1", "productID": "0x2", "sizes": {"extra": ["1920x1080"]}, "variants": ["# + variant + #"]}"#)
        #expect(throws: ProfileError.self) { try profile.override() }
    }

    @Test func hugeRatioBoundsDontOverflow() throws {
        let profile = try Self.profile(#"{"vendorID": "0x1", "productID": "0x2", "nativeSize": "1920x1080", "sizes": {"aspectRatio": {"minWidth": 4294967295}}}"#)
        #expect(throws: ProfileError.self) { try profile.override() }
    }

    @Test func defaultConfigLivesInBundleIDFolder() throws {
        let bundleID = try #require(Bundle.main.bundleIdentifier)
        #expect(ProfileConfig.defaultURL.path.hasSuffix("/Library/Application Support/\(bundleID)/config.json"))
    }

    @Test func missingRatioSourceThrows() throws {
        let profile = try Self.profile(#"{"vendorID": "0x1", "productID": "0x2", "sizes": {"aspectRatio": {"minWidth": 1000}}}"#)
        #expect(throws: ProfileError.self) { try profile.resolvedSizes() }
    }

    @Test func duplicateSizesKeepTheFirst() throws {
        let profile = try Self.profile(#"{"vendorID": "0x1", "productID": "0x2", "sizes": {"extra": ["1280x720", "1600x900", "1280x720"]}}"#)
        #expect(try profile.resolvedSizes().map(\.description) == ["1280x720", "1600x900"])
    }

    @Test func rawProfile() throws {
        let raw = try Self.profile(#"{"vendorID": "0x1", "productID": "0x2", "raw": "<plist/>"}"#)
        #expect(try raw.fileContents() == Data("<plist/>".utf8))

        let mixed = try Self.profile(#"{"vendorID": "0x1", "productID": "0x2", "raw": "<plist/>", "sizes": {"extra": ["1280x720"]}}"#)
        let error = try #require(throws: ProfileError.self) { try mixed.fileContents() }
        guard case .rawWithGeneratedFields = error else { Issue.record("wrong error \(error)"); return }
    }

    @Test func badConfigNamesEntryAndField() throws {
        let badID = try Self.writeConfig(#"{"displays": [{"vendorID": "0x1", "productID": "0x2"}, {"vendorID": "0x1", "productID": "0xZZ"}]}"#)
        let badSize = try Self.writeConfig(#"{"displays": [{"vendorID": "0x1", "productID": "0x2"}, {"vendorID": "0x1", "productID": "0x2", "nativeSize": "1920*1080"}]}"#)
        defer { [badID, badSize].forEach { try? FileManager.default.removeItem(at: $0) } }

        let idMessage = try #require(throws: ProfileError.self) { try ProfileConfig.load(from: badID) }.localizedDescription
        #expect(idMessage.contains("displays[1].productID") && idMessage.contains("0xZZ"))
        let sizeMessage = try #require(throws: ProfileError.self) { try ProfileConfig.load(from: badSize) }.localizedDescription
        #expect(sizeMessage.contains("displays[1].nativeSize") && sizeMessage.contains("1920*1080"))
    }

    @Test func aSyntaxErrorSaysWhereItIs() throws {
        let broken = try Self.writeConfig("{\n  \"displays\": [\n}")
        defer { try? FileManager.default.removeItem(at: broken) }

        let message = try #require(throws: ProfileError.self) { try ProfileConfig.load(from: broken) }.localizedDescription
        #expect(message.hasPrefix("\(broken.lastPathComponent): ") && message.contains("line 3"))
    }

    private static func display(name: String, vendor: UInt32, product: UInt32, native: PixelSize?,
                                current: DisplayMode? = nil, widthMM: Double? = nil) -> Display {
        Display(id: vendor, vendorID: vendor, productID: product, name: name,
                nativeSize: native, isBuiltin: false, isMain: false,
                currentMode: current, physicalWidthMM: widthMM)
    }

    private static func hiDPI(_ width: UInt32, _ height: UInt32) -> DisplayMode {
        DisplayMode(pointSize: PixelSize(width: width, height: height),
                    pixelSize: PixelSize(width: width * 2, height: height * 2), refreshRate: 60)
    }

    @Test func defaultProfileExcludesOddSizes() throws {
        let acer = Self.display(name: "Acer", vendor: 0x472, product: 0xEAA, native: PixelSize(width: 1920, height: 1080))
        let profile = try #require(DisplayProfile.defaultProfile(for: acer))
        #expect(profile.sizes?.aspectRatio?.evenOnly == true)
        #expect(try profile.resolvedSizes().map(\.description) == [
            "1280x720", "1440x810", "1600x900", "1680x945", "1920x1080",
        ])
    }

    @Test func defaultForAcer() throws {
        let acer = Self.display(name: "Acer", vendor: 0x472, product: 0xEAA, native: PixelSize(width: 1920, height: 1080),
                                current: Self.hiDPI(1600, 900), widthMM: 344)
        let profile = try #require(DisplayProfile.defaultProfile(for: acer))
        let sizes = try profile.resolvedSizes()
        #expect(profile.sizes?.aspectRatio?.step == 2)
        #expect(profile.sizes?.aspectRatio?.evenOnly == true)
        #expect(sizes.count == 5)
        #expect(sizes.first?.description == "1280x720" && sizes.last?.description == "1920x1080")
        #expect(sizes.contains(PixelSize(width: 1600, height: 900)))
        #expect(profile.variants == nil)
        #expect(profile.targetDefaultPPMM == 3200.0 / 344.0)
    }

    @Test func defaultForDell() throws {
        let dell = Self.display(name: "Dell", vendor: 0x10AC, product: 0xA132, native: PixelSize(width: 3440, height: 1440),
                                current: Self.hiDPI(2580, 1080), widthMM: 799)
        let profile = try #require(DisplayProfile.defaultProfile(for: dell))
        #expect(profile.sizes?.aspectRatio?.maxWidth == 3053)
        #expect(profile.sizes?.aspectRatio?.step == 1)
        #expect(profile.sizes?.aspectRatio?.evenOnly == true)
        let sizes = try profile.resolvedSizes()
        // Two thirds of 3053 is 2035.3; the even 43:18 sizes from 43 * 48 (2064) up to 3053.
        #expect(sizes.map(\.description) == ["2150x900", "2580x1080", "3010x1260"])
        #expect(sizes.allSatisfy { $0.width % 43 == 0 && $0.height == $0.width / 43 * 18 })
        let targetPPMM = try #require(profile.targetDefaultPPMM)
        #expect(abs(targetPPMM - 5160.0 / 799.0) < 0.001)
    }

    @Test func defaultForWideAndFinePanels() throws {
        for (width, height) in [(5120, 2880), (3000, 2000), (1920, 1200), (1366, 768)] as [(UInt32, UInt32)] {
            let native = PixelSize(width: width, height: height)
            let panel = Self.display(name: "Panel", vendor: 1, product: 2, native: native)
            let profile = try #require(DisplayProfile.defaultProfile(for: panel))
            let sizes = try profile.resolvedSizes()
            #expect(!sizes.isEmpty && sizes.count <= 40, "\(width)x\(height): \(sizes.count) sizes")
            let largest = try #require(sizes.last)
            let maxWidth = try #require(profile.sizes?.aspectRatio?.maxWidth)
            #expect(largest.fitsHiDPI(within: DisplayProfile.fallbackBackingLimit))
            #expect(sizes == sizes.sorted { $0.width < $1.width })
            #expect(largest.width <= maxWidth)
            #expect(try #require(sizes.first).width * 3 >= maxWidth * 2)
            #expect(sizes.allSatisfy { $0.scalesEvenly(on: native) })
        }
    }

    @Test func defaultProfileFollowsTheFramebufferLimit() throws {
        var panel = Self.display(name: "4K", vendor: 1, product: 2, native: PixelSize(width: 3840, height: 2160))
        #expect(try #require(DisplayProfile.defaultProfile(for: panel)).sizes?.aspectRatio?.maxWidth == 3072)
        panel.maxBackingSize = PixelSize(width: 7680, height: 4320)
        #expect(try #require(DisplayProfile.defaultProfile(for: panel)).sizes?.aspectRatio?.maxWidth == 3840)
    }

    @Test func framebufferLimitFromRegistryProperties() throws {
        let properties: [String: Any] = [
            "DisplayAttributes": ["ProductAttributes": ["LegacyManufacturerID": 1138, "ProductID": 3754]],
            "IOMFBMaxSrcPixels": ["MaxSrcRectWidthForPipe": [6144, 0, 0, 0],
                                  "MaxSrcRectHeightForPipe": [4608, 4608, 4608, 4608]],
        ]
        let (model, limit) = try #require(DisplayManager.backingLimit(fromFramebuffer: properties))
        #expect(model == DisplayModelID(vendorID: 0x472, productID: 0xEAA))
        #expect(limit == PixelSize(width: 6144, height: 4608))

        // The built-in panel reports a product ID wider than 32 bits: no model, no limit.
        var builtin = properties
        builtin["DisplayAttributes"] = ["ProductAttributes": ["LegacyManufacturerID": 1552, "ProductID": 54095921624129]]
        #expect(DisplayManager.backingLimit(fromFramebuffer: builtin) == nil)
        #expect(DisplayManager.backingLimit(fromFramebuffer: ["DisplayAttributes": properties["DisplayAttributes"]!]) == nil)
    }

    @Test func noDefaultPPMMForNonHiDPIOrUnlistedMode() throws {
        let native = PixelSize(width: 1920, height: 1080)
        let oneX = DisplayMode(pointSize: native, pixelSize: native, refreshRate: 60)
        // 1536x864 is odd (excluded by evenOnly); 1024x576 is below minWidth.
        for mode in [oneX, Self.hiDPI(1536, 864), Self.hiDPI(1024, 576)] {
            let panel = Self.display(name: "Acer", vendor: 1, product: 2, native: native, current: mode, widthMM: 344)
            #expect(try #require(DisplayProfile.defaultProfile(for: panel)).targetDefaultPPMM == nil)
        }
    }

    @Test func emptyVariantsThrow() throws {
        let profile = DisplayProfile(vendorID: 1, productID: 2, sizes: .init(extra: [PixelSize(width: 1600, height: 900)]),
                                     variants: [])
        let error = try #require(throws: ProfileError.self) { try profile.override() }
        guard case .noVariants = error else { Issue.record("wrong error \(error)"); return }
    }

    @Test func pixelSizeAcceptsTimesSign() {
        #expect(PixelSize("1600×900") == PixelSize(width: 1600, height: 900))
        #expect(PixelSize("1600X900") == PixelSize(width: 1600, height: 900))
    }

    @Test func displayModeDescription() {
        let size = PixelSize(width: 1600, height: 900)
        let doubled = PixelSize(width: 3200, height: 1800)
        #expect(DisplayMode(pointSize: size, pixelSize: doubled, refreshRate: 59.94).description == "1600x900 HiDPI 60 Hz")
        #expect(DisplayMode(pointSize: size, pixelSize: size, refreshRate: 60).description == "1600x900 60 Hz")
        #expect(DisplayMode(pointSize: size, pixelSize: size, refreshRate: 0).description == "1600x900")
    }

    @Test func noNativeSizeNoDefault() {
        #expect(DisplayProfile.defaultProfile(for: Self.display(name: "?", vendor: 1, product: 2, native: nil)) == nil)
    }

    @Test func evenOnlySizesFor1080pAndUltrawide() throws {
        // Native 1920x1080, evenOnly ignores step (here step 2 would otherwise drop 1680x945).
        let acer = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA,
            nativeSize: PixelSize(width: 1920, height: 1080),
            sizes: .init(aspectRatio: .init(minWidth: 1280, maxWidth: 1920, step: 2, evenOnly: true))
        )
        #expect(try acer.resolvedSizes().map(\.description) == [
            "1280x720", "1440x810", "1600x900", "1680x945", "1920x1080",
        ])
        #expect(try acer.override().sizes == acer.resolvedSizes())

        // Native 3440x1440 (43:18), minWidth 1720, maxWidth 3072, evenOnly.
        let dell = DisplayProfile(
            vendorID: 0x10AC, productID: 0xA132,
            nativeSize: PixelSize(width: 3440, height: 1440),
            sizes: .init(aspectRatio: .init(minWidth: 1720, maxWidth: 3072, step: 3, evenOnly: true))
        )
        #expect(try dell.resolvedSizes().map(\.description) == [
            "1720x720", "2150x900", "2580x1080", "3010x1260",
        ])
        #expect(try dell.override().sizes == dell.resolvedSizes())
    }

    @Test func evenOnlyNeverFiltersExtrasAndUsesNativeOrRatioOf() throws {
        // Extra sizes are kept verbatim even when they don't scale evenly.
        let withExtras = DisplayProfile(
            vendorID: 1, productID: 2,
            nativeSize: PixelSize(width: 1920, height: 1080),
            sizes: .init(
                aspectRatio: .init(minWidth: 1280, maxWidth: 1600, evenOnly: true),
                extra: [PixelSize(width: 1296, height: 729), PixelSize(width: 1600, height: 1000)]
            )
        )
        #expect(try withExtras.resolvedSizes().map(\.description) == [
            "1296x729", "1600x1000", "1280x720", "1440x810", "1600x900",
        ])

        // Without nativeSize, evenOnly filters against range.of.
        let usingOf = DisplayProfile(
            vendorID: 1, productID: 2,
            sizes: .init(aspectRatio: .init(of: PixelSize(width: 3440, height: 1440),
                                            minWidth: 1720, maxWidth: 3072, evenOnly: true))
        )
        #expect(try usingOf.resolvedSizes().map(\.description) == [
            "1720x720", "2150x900", "2580x1080", "3010x1260",
        ])

        // With both nativeSize and range.of, evenOnly filters against nativeSize.
        let nativeAndOf = DisplayProfile(
            vendorID: 1, productID: 2,
            nativeSize: PixelSize(width: 1920, height: 1080),
            sizes: .init(aspectRatio: .init(of: PixelSize(width: 2560, height: 1440),
                                            minWidth: 1280, maxWidth: 1920, evenOnly: true))
        )
        #expect(try nativeAndOf.resolvedSizes().map(\.description) == [
            "1280x720", "1440x810", "1600x900", "1680x945", "1920x1080",
        ])
    }

    @Test func evenOnlyJSONRoundTrip() throws {
        let base = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA,
            nativeSize: PixelSize(width: 1920, height: 1080),
            sizes: .init(aspectRatio: .init(minWidth: 1280, maxWidth: 1920, evenOnly: nil))
        )
        let nilJSON = String(decoding: try ProfileConfig(displays: [base]).jsonData(), as: UTF8.self)
        #expect(!nilJSON.contains("evenOnly"))

        var explicitFalse = base
        explicitFalse.sizes?.aspectRatio?.evenOnly = false
        let falseJSON = String(decoding: try ProfileConfig(displays: [explicitFalse]).jsonData(), as: UTF8.self)
        #expect(!falseJSON.contains("evenOnly"))
        let decodedFalse = try JSONDecoder().decode(ProfileConfig.self, from: Data(falseJSON.utf8))
        #expect(decodedFalse.displays[0].sizes?.aspectRatio?.evenOnly == nil)

        var explicitTrue = base
        explicitTrue.sizes?.aspectRatio?.evenOnly = true
        let trueJSON = String(decoding: try ProfileConfig(displays: [explicitTrue]).jsonData(), as: UTF8.self)
        #expect(trueJSON.contains(#""evenOnly" : true"#))
        let decodedTrue = try JSONDecoder().decode(ProfileConfig.self, from: Data(trueJSON.utf8))
        #expect(decodedTrue.displays[0] == explicitTrue)
        #expect(decodedTrue.displays[0].sizes?.aspectRatio?.evenOnly == true)
    }

    @Test func settingsDefaultWhenMissing() throws {
        let missing = try JSONDecoder().decode(ProfileConfig.self, from: Data(#"{"version":1,"displays":[]}"#.utf8))
        #expect(missing.settings == AppSettings())
        #expect(missing.settings.dithering == .system)
        #expect(!missing.hasEnabledJob)

        let emptySettings = try JSONDecoder().decode(ProfileConfig.self, from: Data(#"{"version":1,"displays":[],"settings":{}}"#.utf8))
        #expect(emptySettings.settings == AppSettings())
        #expect(!emptySettings.hasEnabledJob)
    }

    @Test func ditheringOffDecodes() throws {
        let config = try JSONDecoder().decode(
            ProfileConfig.self,
            from: Data(#"{"version":1,"displays":[],"settings":{"dithering":"off"}}"#.utf8)
        )
        #expect(config.settings.dithering == .off)
        #expect(config.hasEnabledJob)
        #expect(DitheringSetting.system.label == "System")
        #expect(DitheringSetting.off.label == "Off")
    }

    @Test func invalidDitheringNamesField() throws {
        let url = try Self.writeConfig(#"{"version":1,"displays":[],"settings":{"dithering":"sometimes"}}"#)
        defer { try? FileManager.default.removeItem(at: url) }

        let error = try #require(throws: ProfileError.self) { try ProfileConfig.load(from: url) }
        guard case .invalidConfig(let message) = error else {
            Issue.record("wrong error \(error)")
            return
        }
        #expect(message.contains("settings.dithering"))
    }

    @Test func defaultSettingsNotWritten() throws {
        let json = String(decoding: try ProfileConfig(displays: []).jsonData(), as: UTF8.self)
        #expect(!json.contains(#""settings""#))
    }

    @Test func ditheringOffRoundTrips() throws {
        let original = ProfileConfig(displays: [], settings: AppSettings(dithering: .off))
        let data = try original.jsonData()
        let decoded = try JSONDecoder().decode(ProfileConfig.self, from: data)
        #expect(decoded == original)
    }
}
