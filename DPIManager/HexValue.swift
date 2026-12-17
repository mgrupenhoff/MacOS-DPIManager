import Foundation

/// An unsigned 32-bit number written as `0x` followed by lowercase hex, as in
/// JSON profiles and in messages ("0x472").
struct HexValue: Codable, Equatable, CustomStringConvertible {
    let value: UInt32

    init(_ value: UInt32) { self.value = value }

    var description: String { "0x" + String(value, radix: 16) }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard text.hasPrefix("0x"), let value = UInt32(text.dropFirst(2), radix: 16) else {
            throw DecodingError.dataCorruptedError(in: container,
                debugDescription: "Invalid hex number '\(text)'. Use 0x followed by hex digits, e.g. 0x472.")
        }
        self.value = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}
