import Foundation
import Testing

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
