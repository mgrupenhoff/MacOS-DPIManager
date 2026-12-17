import Foundation

/// A width × height in pixels.
struct PixelSize: Hashable {
    let width: UInt32
    let height: UInt32

    var area: UInt64 { UInt64(width) * UInt64(height) }

    /// Every size with exactly `native`'s aspect ratio, from `minWidth` up to
    /// `maxWidth` (default: the native width), ascending. Sizes are k times the
    /// reduced ratio, so heights are whole numbers: 1920x1080 is 16:9 and gives
    /// (16k, 9k); 3440x1440 is 43:18 and gives (43k, 18k). Only every `step`th k is used.
    static func aspectRatioSizes(of native: PixelSize, minWidth: UInt32, maxWidth: UInt32?, step: UInt32 = 1) -> [PixelSize] {
        let ratio = native.reducedRatio
        let ratioWidth = ratio.width
        let ratioHeight = ratio.height
        let first = minWidth / ratioWidth + (minWidth % ratioWidth == 0 ? 0 : 1)
        let last = (maxWidth ?? native.width) / ratioWidth
        guard step > 0, first <= last else { return [] }
        return stride(from: first, through: last, by: Int(step)).map {
            PixelSize(width: ratioWidth * $0, height: ratioHeight * $0)
        }
    }

    /// The smallest whole-number size with this aspect ratio: 1920x1080 gives 16x9.
    var reducedRatio: PixelSize {
        let divisor = Self.gcd(width, height)
        return PixelSize(width: width / divisor, height: height / divisor)
    }

    private static func gcd(_ a: UInt32, _ b: UInt32) -> UInt32 {
        b == 0 ? a : gcd(b, a % b)
    }
}

/// The text form `1920x1080`, also used in JSON.
extension PixelSize: LosslessStringConvertible, Codable {
    /// Accepts exactly `<width>x<height>` (also `X` or `×` as the separator), each
    /// 1...16384 (so doubling can't overflow), ignoring surrounding whitespace.
    init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(omittingEmptySubsequences: false, whereSeparator: { "xX×".contains($0) })
        guard parts.count == 2,
              let width = UInt32(parts[0]), let height = UInt32(parts[1]),
              (1...16384).contains(width), (1...16384).contains(height) else { return nil }
        self.init(width: width, height: height)
    }

    var description: String { "\(width)x\(height)" }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let size = PixelSize(text) else {
            throw DecodingError.dataCorruptedError(in: container,
                debugDescription: "Invalid size '\(text)'. Use WIDTHxHEIGHT with each value between 1 and 16384.")
        }
        self = size
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// The contents of a display override file
/// (/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-<hex>/DisplayProductID-<hex>).
struct DisplayOverride {
    /// How each size is written to `scale-resolutions`: the size multiplied by
    /// `scale` (2 = HiDPI backing store), followed by optional 32-bit flag words.
    struct Variant: Hashable {
        let scale: UInt32
        let flags: [UInt32]
    }

    /// The two entries per size that DPIManager has always installed, as macOS
    /// actually decodes them from files written by earlier versions.
    static let defaultVariants = [
        Variant(scale: 2, flags: []),
        Variant(scale: 2, flags: [0x0000_0004, 0x0080_0000]),
    ]

    static let overridesRoot = URL(fileURLWithPath: "/Library/Displays/Contents/Resources/Overrides")

    /// Where macOS looks for a display's override. Hex is lowercase and unpadded,
    /// as in macOS's own overrides (DisplayVendorID-472/DisplayProductID-eaa).
    static func fileURL(vendorID: UInt32, productID: UInt32, root: URL = overridesRoot) -> URL {
        root.appendingPathComponent("DisplayVendorID-\(String(vendorID, radix: 16))", isDirectory: true)
            .appendingPathComponent("DisplayProductID-\(String(productID, radix: 16))")
    }

    let vendorID: UInt32
    let productID: UInt32
    let sizes: [PixelSize]
    var variants = defaultVariants
    /// The panel's native resolution. Without it macOS may guess a different
    /// native size and offer HiDPI modes of the wrong aspect ratio.
    var nativeSize: PixelSize?
    var targetDefaultPPMM: Double?

    /// `scale-resolutions` entries: big-endian UInt32 width, height, then flags.
    var scaleResolutions: [Data] {
        sizes.flatMap { size in
            variants.map { variant in
                Self.bigEndianData([size.width * variant.scale, size.height * variant.scale] + variant.flags)
            }
        }
    }

    var propertyList: [String: Any] {
        var plist: [String: Any] = [
            "DisplayVendorID": vendorID,
            "DisplayProductID": productID,
            "scale-resolutions": scaleResolutions,
        ]
        if let nativeSize {
            plist["DisplayPixelDimensions"] = Self.bigEndianData([nativeSize.width, nativeSize.height])
        }
        if let targetDefaultPPMM {
            plist["target-default-ppmm"] = targetDefaultPPMM
        }
        return plist
    }

    func xmlData() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: propertyList, format: .xml, options: 0)
    }

    private static func bigEndianData(_ values: [UInt32]) -> Data {
        values.reduce(into: Data()) { data, value in
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
    }
}

/// JSON form: `{"scale": 2}` or `{"scale": 2, "flags": ["0x9", "0x200000"]}`.
extension DisplayOverride.Variant: Codable {
    private enum CodingKeys: String, CodingKey { case scale, flags }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        scale = try container.decode(UInt32.self, forKey: .scale)
        flags = try container.decodeIfPresent([HexValue].self, forKey: .flags)?.map(\.value) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(scale, forKey: .scale)
        if !flags.isEmpty {
            try container.encode(flags.map(HexValue.init), forKey: .flags)
        }
    }
}

/// The fields DPIManager needs from the base block of a display's EDID.
struct EDID {
    /// IDs as CGDisplayVendorNumber, CGDisplayModelNumber and CGDisplaySerialNumber report them.
    let vendorID: UInt32
    let productID: UInt32
    let serialNumber: UInt32
    /// The active size of the first detailed timing, which EDID defines as the
    /// preferred timing (the panel's native resolution). Nil when that slot holds
    /// a display descriptor. Its 12-bit fields can't describe sizes above 4095.
    let preferredSize: PixelSize?

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 128, bytes.starts(with: [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]) else {
            return nil
        }
        vendorID = UInt32(bytes[8]) << 8 | UInt32(bytes[9])
        productID = UInt32(bytes[11]) << 8 | UInt32(bytes[10])
        serialNumber = UInt32(bytes[15]) << 24 | UInt32(bytes[14]) << 16 | UInt32(bytes[13]) << 8 | UInt32(bytes[12])

        let dtd = Array(bytes[54..<72])
        let pixelClock = UInt32(dtd[1]) << 8 | UInt32(dtd[0])
        let width = UInt32(dtd[4] >> 4) << 8 | UInt32(dtd[2])
        let height = UInt32(dtd[7] >> 4) << 8 | UInt32(dtd[5])
        preferredSize = pixelClock != 0 && width > 0 && height > 0 ? PixelSize(width: width, height: height) : nil
    }
}
