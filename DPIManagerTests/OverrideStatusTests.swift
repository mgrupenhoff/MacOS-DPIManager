import Foundation
import Testing
@testable import DPIManager

struct OverrideStatusTests {
    private static let dellRaw = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0">
            <dict>
                <key>DisplayProductID</key>
                <integer>41266</integer>
                <key>DisplayVendorID</key>
                <integer>4268</integer>
            </dict>
        </plist>
        """

    /// A temporary overrides root, removed when the test ends.
    private final class TempRoot {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DPIManagerTests-\(UUID().uuidString)", isDirectory: true)
        init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }

        func install(_ data: Data, for profile: DisplayProfile) throws {
            let file = DisplayOverride.fileURL(vendorID: profile.vendorID, productID: profile.productID, root: url)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }

        var files: [String] {
            (FileManager.default.enumerator(atPath: url.path)?.allObjects as? [String] ?? []).sorted()
        }
    }

    private static func fixtureProfile(vendorID: UInt32, productID: UInt32) throws -> DisplayProfile {
        try #require(ProfileConfig.load(from: Fixtures.url("config.json")).profile(vendorID: vendorID, productID: productID))
    }

    private static func acer() throws -> DisplayProfile { try fixtureProfile(vendorID: 0x472, productID: 0xEAA) }

    private static func simple(vendorID: UInt32 = 0x10AC, productID: UInt32 = 0xA132, sizes: [PixelSize]) -> DisplayProfile {
        DisplayProfile(vendorID: vendorID, productID: productID, sizes: .init(extra: sizes))
    }

    @Test func missingWhenNoFile() throws {
        let root = try TempRoot()
        let status = try OverrideStatus.check(Self.acer(), root: root.url)
        #expect(status.state == .missing && status.changes.isEmpty)
        #expect(status.fileURL.path == root.url.path + "/DisplayVendorID-472/DisplayProductID-eaa")
    }

    @Test func identicalIgnoresOrder() throws {
        let root = try TempRoot()
        let profile = try Self.acer()
        var plist = try profile.override().propertyList
        plist["scale-resolutions"] = try profile.override().scaleResolutions.reversed() as [Data]
        try root.install(PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), for: profile)
        #expect(try OverrideStatus.check(profile, root: root.url).state == .identical)
    }

    @Test func diffListsAddedAndRemovedEntries() throws {
        let root = try TempRoot()
        let profile = try Self.acer()
        var minimal = profile
        minimal.sizes = .init(extra: [PixelSize(width: 1600, height: 900)])
        minimal.variants = [.init(scale: 2, flags: [])]
        try root.install(minimal.fileContents(), for: profile)

        let status = try OverrideStatus.check(profile, root: root.url)
        #expect(status.state == .different)
        #expect(status.changes.contains("+ 1280x720"))
        #expect(status.changes.contains("+ 2560x1440 +0000000900200000"))
        #expect(!status.changes.contains { $0.hasPrefix("-") })
    }

    @Test func diffListsRemovedEntries() throws {
        let root = try TempRoot()
        let installed = Self.simple(sizes: [PixelSize(width: 1600, height: 900), PixelSize(width: 1280, height: 720)])
        try root.install(installed.fileContents(), for: installed)

        let status = try OverrideStatus.check(Self.simple(sizes: [PixelSize(width: 1600, height: 900)]), root: root.url)
        #expect(status.changes == ["- 2560x1440"])
    }

    @Test func diffShowsChangedScalar() throws {
        let root = try TempRoot()
        var installed = try Self.fixtureProfile(vendorID: 0x10AC, productID: 0xA132)
        let wanted = installed
        installed.targetDefaultPPMM = 6.45
        try root.install(installed.fileContents(), for: wanted)

        let status = try OverrideStatus.check(wanted, root: root.url)
        #expect(status.changes == ["target-default-ppmm: 6.45 -> 10.0699301"])
    }

    @Test func unparseableInstalledFile() throws {
        let root = try TempRoot()
        let profile = try Self.acer()
        try root.install(Data("<plist".utf8), for: profile)

        let status = try OverrideStatus.check(profile, root: root.url)
        #expect(status.state == .different)
        #expect(status.changes.count == 1)
        #expect(status.changes.first?.hasPrefix("installed file doesn't parse") == true)
    }

    @Test func rawComparesIgnoringWhitespace() throws {
        let root = try TempRoot()
        let profile = DisplayProfile(vendorID: 0x10AC, productID: 0xA132, raw: Self.dellRaw)
        let reindented = Self.dellRaw.replacingOccurrences(of: "    ", with: "\t\t").replacingOccurrences(of: "\n", with: "\r\n")
        try root.install(Data(reindented.utf8), for: profile)
        #expect(try OverrideStatus.check(profile, root: root.url).state == .identical)

        try root.install(Data(reindented.replacingOccurrences(of: "41266", with: "41267").utf8), for: profile)
        #expect(try OverrideStatus.check(profile, root: root.url).state == .different)
    }

    @Test func sameVendorDifferentProducts() throws {
        let root = try TempRoot()
        let first = Self.simple(productID: 0xA132, sizes: [PixelSize(width: 1600, height: 900)])
        let second = Self.simple(productID: 0xA133, sizes: [PixelSize(width: 1600, height: 900)])
        try root.install(first.fileContents(), for: first)

        let firstStatus = try OverrideStatus.check(first, root: root.url)
        let secondStatus = try OverrideStatus.check(second, root: root.url)
        #expect(firstStatus.state == .identical)
        #expect(secondStatus.state == .missing)
        #expect(firstStatus.fileURL != secondStatus.fileURL)
        #expect(firstStatus.fileURL.deletingLastPathComponent() == secondStatus.fileURL.deletingLastPathComponent())
    }

    @Test func checkWritesNothing() throws {
        let root = try TempRoot()
        let profile = try Self.acer()
        try root.install(Data("<plist".utf8), for: profile)
        let before = root.files
        _ = try OverrideStatus.check(profile, root: root.url)
        _ = try OverrideStatus.check(Self.simple(sizes: [PixelSize(width: 1600, height: 900)]), root: root.url)
        #expect(root.files == before)
    }
}
