import Foundation
import Testing
@testable import DPIManager

struct CommandLineToolTests {
    private struct Capture: TextOutputStream {
        var text = ""
        mutating func write(_ string: String) { text += string }
    }

    private static let acerProfile = DisplayProfile(name: "Acer", vendorID: 0x472, productID: 0xEAA,
                                                    sizes: .init(extra: [PixelSize(width: 1600, height: 900)]))
    private static let dellProfile = DisplayProfile(name: "Dell", vendorID: 0x10AC, productID: 0xA132,
                                                    sizes: .init(extra: [PixelSize(width: 2560, height: 1080)]))

    private static func display(_ name: String, vendor: UInt32, product: UInt32, builtin: Bool = false) -> Display {
        Display(id: "\(vendor)-\(product)", index: 0, vendorID: vendor, productID: product, name: name,
                isAppleSilicon: true, nativeSize: PixelSize(width: 1920, height: 1080), isBuiltin: builtin, isMain: false,
                currentMode: PixelSize(width: 3200, height: 1800), physicalWidthMM: 344)
    }

    private static let displays = [
        display("Built-in", vendor: 0x610, product: 0xA050, builtin: true),
        display("Acer PM161Q", vendor: 0x472, product: 0xEAA),
        display("New Monitor", vendor: 0x1234, product: 0x5678),
    ]

    /// A temporary overrides root with the Acer profile's file installed.
    private static func installedRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DPIManagerTests-\(UUID().uuidString)", isDirectory: true)
        let file = DisplayOverride.fileURL(vendorID: 0x472, productID: 0xEAA, root: root)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try acerProfile.fileContents().write(to: file)
        return root
    }

    private static func run(_ args: [String], root: URL) -> (status: Int32, output: String) {
        var output = Capture()
        let status = CommandLineTool.run(args, config: ProfileConfig(displays: [acerProfile, dellProfile]),
                                         root: root, displays: displays, output: &output)
        return (status, output.text)
    }

    @Test func statusReportsProfilesAndDisplays() throws {
        let root = try Self.installedRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (status, output) = Self.run(["status"], root: root)
        let lines = output.split(separator: "\n").map(String.init)
        #expect(status == 0)
        #expect(lines.contains("override Acer identical \(root.path)/DisplayVendorID-472/DisplayProductID-eaa"))
        #expect(lines.contains("override Dell missing \(root.path)/DisplayVendorID-10ac/DisplayProductID-a132"))
        #expect(lines.contains { $0.hasPrefix("DisplayResolutionEnabled: ") })
        #expect(lines.contains("connected Acer PM161Q 0x472:0xeaa has profile current 3200x1800"))
        #expect(lines.contains("connected New Monitor 0x1234:0x5678 no profile current 3200x1800"))
        #expect(!output.contains("Built-in"))
    }

    @Test func dryRunShowsChangesAndWritesNothing() throws {
        let root = try Self.installedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = DisplayOverride.fileURL(vendorID: 0x472, productID: 0xEAA, root: root)
        try Data("<plist".utf8).write(to: file)
        let before = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()

        let (status, output) = Self.run(["install", "--dry-run"], root: root)
        #expect(status == 0)
        #expect(output.contains("override Acer different"))
        #expect(output.contains("\n  installed file doesn't parse"))
        #expect(try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted() == before)
        #expect(try Data(contentsOf: file) == Data("<plist".utf8))
    }

    @Test func installWithoutDryRunIsRefused() throws {
        let root = try Self.installedRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let (status, output) = Self.run(["install"], root: root)
        #expect(status == 2 && output.isEmpty)
    }

    @Test func defaultProfileCoversUnprofiledExternalDisplays() throws {
        let (status, output) = Self.run(["default-profile"], root: FileManager.default.temporaryDirectory)
        #expect(status == 0)
        let config = try JSONDecoder().decode(ProfileConfig.self, from: Data(output.utf8))
        #expect(config.displays.map(\.name) == ["New Monitor"])
        #expect(config.displays.first?.vendorID == 0x1234)
    }

    @Test(arguments: [["--bogus"], ["status", "--bogus"], ["status", "--config"], ["status", "--dry-run"], ["nothing"], []])
    func badArgumentsAreUsageErrors(args: [String]) {
        let (status, _) = Self.run(args, root: FileManager.default.temporaryDirectory)
        #expect(status == 64)
    }
}
