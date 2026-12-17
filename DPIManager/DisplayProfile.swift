import Foundation

enum ProfileError: LocalizedError {
    case noSizes(display: String)
    case noVariants(display: String)
    case rawProfile(display: String)
    case rawWithGeneratedFields(display: String)
    case missingAspectRatioSource(display: String)
    case entryTooLarge(display: String, entry: String)
    case invalidConfig(String)

    var errorDescription: String? {
        switch self {
        case .noSizes(let display):
            "\(display): the profile yields no sizes. Check sizes.extra and the aspectRatio minWidth, maxWidth and step."
        case .noVariants(let display):
            "\(display): variants is empty, so the override would have no entries. Remove it for the default or list at least one."
        case .rawProfile(let display):
            "\(display): a raw profile is installed verbatim and has no generated override."
        case .rawWithGeneratedFields(let display):
            "\(display): raw can't be combined with sizes, variants, nativeSize or targetDefaultPPMM."
        case .missingAspectRatioSource(let display):
            "\(display): sizes.aspectRatio needs a ratio source. Set nativeSize or sizes.aspectRatio.of."
        case .entryTooLarge(let display, let entry):
            "\(display): \(entry) is larger than \(DisplayProfile.maxEntrySide) pixels on a side. Check the sizes and variant scales."
        case .invalidConfig(let message):
            message
        }
    }
}

/// How one display's override file is made: a native size, the sizes to offer
/// and how each is written. Stored as JSON in `ProfileConfig`.
struct DisplayProfile: Equatable, DisplayModelIdentified {
    struct AspectRatioRange: Codable, Equatable {
        /// The size whose aspect ratio is used. Defaults to the profile's `nativeSize`.
        var of: PixelSize?
        var minWidth: UInt32
        /// Defaults to the width of `of`.
        var maxWidth: UInt32?
        /// Use every `step`th multiple of the reduced ratio. Defaults to 1.
        var step: UInt32?
    }

    struct Sizes: Codable, Equatable {
        var aspectRatio: AspectRatioRange?
        var extra: [PixelSize]?
    }

    /// The widest HiDPI backing store reported for the base M1 and M2 (not tested
    /// here). Used as a cap for every chip until the limits of others are checked.
    static let maxBackingWidth: UInt32 = 6144

    /// Plain 2x only: the plain entry alone gives the HiDPI mode, and Apple's own
    /// overrides never use the 0x4/0x00800000 flags that DPIManager used to add.
    static let defaultVariants = [DisplayOverride.Variant(scale: 2, flags: [])]

    /// The largest width or height of a `scale-resolutions` entry (size × scale).
    /// Far above any real backing store, and keeps the arithmetic from overflowing.
    static let maxEntrySide: UInt32 = 32768

    var name: String?
    var vendorID: UInt32
    var productID: UInt32
    /// Written as `DisplayPixelDimensions`.
    var nativeSize: PixelSize?
    var sizes: Sizes?
    /// Defaults to `defaultVariants`.
    var variants: [DisplayOverride.Variant]?
    var targetDefaultPPMM: Double?
    /// The file's exact contents. Excludes every generated field.
    var raw: String?

    /// A starting profile for a connected display: its detected native size and
    /// the exact-ratio sizes from the largest width the 2x backing store allows
    /// (at most the native width) down to two thirds of it. The step keeps sizes
    /// at least 32 pixels apart, which also keeps the list short for fine ratios.
    /// Nil when the native size is unknown or too wide to have a size.
    static func defaultProfile(for display: Display) -> DisplayProfile? {
        guard let native = display.nativeSize else { return nil }
        let ratioWidth = native.reducedRatio.width
        let largestWidth = min(native.width, maxBackingWidth / 2) / ratioWidth * ratioWidth
        guard largestWidth > 0 else { return nil }

        let step = (32 + ratioWidth - 1) / ratioWidth
        let largest = largestWidth / ratioWidth
        let twoThirds = (2 * largestWidth + 3 * ratioWidth - 1) / (3 * ratioWidth)
        // The smallest k from two thirds up that still lands on the largest size.
        let smallest = largest - (largest - twoThirds) / step * step
        let range = AspectRatioRange(minWidth: smallest * ratioWidth, maxWidth: largestWidth, step: step)
        var profile = DisplayProfile(name: display.name, vendorID: display.vendorID, productID: display.productID,
                                     nativeSize: native, sizes: Sizes(aspectRatio: range))

        // A profile whose sizes can't be resolved has no sizes to match, so it gets no default PPMM.
        if let mode = display.currentMode, mode.isHiDPI, let widthMM = display.physicalWidthMM,
           (try? profile.resolvedSizes())?.contains(mode.pointSize) == true {
            profile.targetDefaultPPMM = targetPPMM(looksLikeWidth: mode.pointSize.width, physicalWidthMM: widthMM)
        }
        return profile
    }

    /// The `target-default-ppmm` that makes a mode the "Default": macOS labels
    /// the mode whose backing pixels per millimeter of physical width are closest to it.
    /// A HiDPI mode's backing width is twice its "looks like" width.
    static func targetPPMM(looksLikeWidth: UInt32, physicalWidthMM: Double) -> Double {
        2 * Double(looksLikeWidth) / physicalWidthMM
    }

    /// How messages refer to this display: its name, else its IDs.
    var label: String { name ?? modelIDDescription }

    /// Sizes in file order: `extra` first, then the aspect-ratio range; duplicates dropped, first kept.
    func resolvedSizes() throws -> [PixelSize] {
        var sizes = sizes?.extra ?? []
        if let range = self.sizes?.aspectRatio {
            guard let source = range.of ?? nativeSize else {
                throw ProfileError.missingAspectRatioSource(display: label)
            }
            sizes += PixelSize.aspectRatioSizes(of: source, minWidth: range.minWidth,
                                                maxWidth: range.maxWidth, step: range.step ?? 1)
        }
        var seen = Set<PixelSize>()
        return sizes.filter { seen.insert($0).inserted }
    }

    /// The generated override. Throws for raw profiles and when there are no sizes.
    func override() throws -> DisplayOverride {
        guard raw == nil else { throw ProfileError.rawProfile(display: label) }
        let sizes = try resolvedSizes()
        guard !sizes.isEmpty else { throw ProfileError.noSizes(display: label) }
        let variants = variants ?? Self.defaultVariants
        guard !variants.isEmpty else { throw ProfileError.noVariants(display: label) }
        let largest = sizes.map { max($0.width, $0.height) }.max() ?? 0
        for variant in variants where variant.scale == 0 || UInt64(largest) * UInt64(variant.scale) > UInt64(Self.maxEntrySide) {
            throw ProfileError.entryTooLarge(display: label, entry: "scale \(variant.scale)")
        }
        return DisplayOverride(vendorID: vendorID, productID: productID, sizes: sizes, variants: variants,
                               nativeSize: nativeSize, targetDefaultPPMM: targetDefaultPPMM)
    }

    /// Exactly the bytes to install: `raw` as UTF-8, else the generated override.
    func fileContents() throws -> Data {
        guard let raw else { return try override().xmlData() }
        guard sizes == nil, variants == nil, nativeSize == nil, targetDefaultPPMM == nil else {
            throw ProfileError.rawWithGeneratedFields(display: label)
        }
        return Data(raw.utf8)
    }
}

/// JSON form: IDs are hex strings (`"0x472"`), sizes are `"1920x1080"`.
extension DisplayProfile: Codable {
    private enum CodingKeys: String, CodingKey {
        case name, vendorID, productID, nativeSize, sizes, variants, targetDefaultPPMM, raw
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        vendorID = try container.decode(HexValue.self, forKey: .vendorID).value
        productID = try container.decode(HexValue.self, forKey: .productID).value
        nativeSize = try container.decodeIfPresent(PixelSize.self, forKey: .nativeSize)
        sizes = try container.decodeIfPresent(Sizes.self, forKey: .sizes)
        variants = try container.decodeIfPresent([DisplayOverride.Variant].self, forKey: .variants)
        targetDefaultPPMM = try container.decodeIfPresent(Double.self, forKey: .targetDefaultPPMM)
        raw = try container.decodeIfPresent(String.self, forKey: .raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encode(HexValue(vendorID), forKey: .vendorID)
        try container.encode(HexValue(productID), forKey: .productID)
        try container.encodeIfPresent(nativeSize, forKey: .nativeSize)
        try container.encodeIfPresent(sizes, forKey: .sizes)
        try container.encodeIfPresent(variants, forKey: .variants)
        try container.encodeIfPresent(targetDefaultPPMM, forKey: .targetDefaultPPMM)
        try container.encodeIfPresent(raw, forKey: .raw)
    }
}

/// The user's profiles, stored as JSON.
struct ProfileConfig: Equatable {
    var version = 1
    var displays: [DisplayProfile]

    /// `~/Library/Application Support/<bundle ID>/config.json`, so builds with
    /// different bundle IDs (upstream, other forks) keep separate configs.
    static let defaultURL = URL.applicationSupportDirectory
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "DPIManager", isDirectory: true)
        .appendingPathComponent("config.json")

    /// A missing file is an empty config. Decoding errors name the entry and field, e.g. `displays[1].productID`.
    static func load(from url: URL = defaultURL) throws -> ProfileConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return ProfileConfig(displays: []) }
        do {
            return try JSONDecoder().decode(ProfileConfig.self, from: Data(contentsOf: url))
        } catch let error as DecodingError {
            throw ProfileError.invalidConfig("\(url.path): \(error.configDescription)")
        }
    }

    func save(to url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jsonData().write(to: url, options: .atomic)
    }

    /// Pretty-printed with sorted keys, so the file diffs well in dotfiles.
    func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    func profile(vendorID: UInt32, productID: UInt32) -> DisplayProfile? {
        displays.first { $0.vendorID == vendorID && $0.productID == productID }
    }
}

extension ProfileConfig: Codable {
    private enum CodingKeys: String, CodingKey { case version, displays }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        displays = try container.decode([DisplayProfile].self, forKey: .displays)
    }
}

private extension DecodingError {
    /// The problem prefixed by where it is, e.g. `displays[1].productID: Invalid hex number '0xZZ'. …`.
    var configDescription: String {
        let context: Context
        var missingKey: CodingKey?
        switch self {
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): context = c
        case .keyNotFound(let key, let c): (context, missingKey) = (c, key)
        @unknown default: return localizedDescription
        }
        let path = (context.codingPath + [missingKey].compactMap { $0 }).reduce(into: "") { path, key in
            if let index = key.intValue { path += "[\(index)]" } else { path += (path.isEmpty ? "" : ".") + key.stringValue }
        }
        let problem = missingKey == nil ? context.debugDescription : "missing value"
        return path.isEmpty ? problem : "\(path): \(problem)"
    }
}
