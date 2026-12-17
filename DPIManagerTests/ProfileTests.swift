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

    private static func display(name: String, vendor: UInt32, product: UInt32, native: PixelSize?,
                                current: PixelSize? = nil, widthMM: Double? = nil) -> Display {
        Display(id: "\(vendor)-\(product)", index: 0, vendorID: vendor, productID: product, name: name,
                isAppleSilicon: true, nativeSize: native, isBuiltin: false, isMain: false, currentMode: current, physicalWidthMM: widthMM)
    }

    @Test func defaultForAcer() throws {
        let acer = Self.display(name: "Acer", vendor: 0x472, product: 0xEAA, native: PixelSize(width: 1920, height: 1080),
                                current: PixelSize(width: 3200, height: 1800), widthMM: 344)
        let profile = try #require(DisplayProfile.defaultProfile(for: acer))
        let sizes = try profile.resolvedSizes()
        #expect(sizes.count == 41)
        #expect(sizes.first?.description == "1280x720" && sizes.last?.description == "1920x1080")
        #expect(profile.variants == nil)
        #expect(profile.targetDefaultPPMM == 3200.0 / 344.0)
    }

    @Test func defaultForDell() throws {
        let dell = Self.display(name: "Dell", vendor: 0x10AC, product: 0xA132, native: PixelSize(width: 3440, height: 1440))
        let profile = try #require(DisplayProfile.defaultProfile(for: dell))
        #expect(profile.sizes?.aspectRatio?.minWidth == 2294)
        #expect(profile.sizes?.aspectRatio?.maxWidth == 3072)
        let sizes = try profile.resolvedSizes()
        #expect(sizes.count == 18)
        #expect(sizes.first?.description == "2322x972" && sizes.last?.description == "3053x1278")
        #expect(profile.targetDefaultPPMM == nil)
    }

    @Test func dellPPMMMatchesFinding() {
        #expect(abs(DisplayProfile.targetPPMM(backingWidth: 5160, physicalWidthMM: 799) - 6.458) < 0.001)
    }

    @Test func noNativeSizeNoDefault() {
        #expect(DisplayProfile.defaultProfile(for: Self.display(name: "?", vendor: 1, product: 2, native: nil)) == nil)
    }
}
