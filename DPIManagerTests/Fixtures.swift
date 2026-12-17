import Foundation
import Testing
@testable import DPIManager

/// Files in Fixtures/. The plists were generated independently in Python
/// (struct.pack + plistlib); both sides of a comparison are parsed with Apple's
/// decoder, which is what WindowServer uses.
enum Fixtures {
    static func url(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
    }

    static func plist(_ name: String) throws -> NSDictionary {
        try parse(Data(contentsOf: url(name)))
    }

    static func parse(_ data: Data) throws -> NSDictionary {
        try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary)
    }
}

/// A temporary overrides root (or any scratch folder), removed when the test ends.
final class TempRoot {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("DPIManagerTests-\(UUID().uuidString)", isDirectory: true)
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    /// Puts `data` where macOS would look for `display`'s override under this root.
    func install(_ data: Data, for display: some DisplayModelIdentified) throws {
        let file = DisplayOverride.fileURL(vendorID: display.vendorID, productID: display.productID, root: url)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    /// Every file and folder below the root, relative to it.
    var files: [String] {
        (FileManager.default.enumerator(atPath: url.path)?.allObjects as? [String] ?? []).sorted()
    }
}
