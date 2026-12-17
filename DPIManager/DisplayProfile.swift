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
    struct AspectRatioRange: Equatable {
        /// The size whose aspect ratio is used. Defaults to the profile's `nativeSize`.
        var of: PixelSize?
        var minWidth: UInt32
        /// Defaults to the width of `of`.
        var maxWidth: UInt32?
        /// Use every `step`th multiple of the reduced ratio. Defaults to 1.
        var step: UInt32?
        /// Keep only sizes that scale evenly on the panel's native size, ignoring `step`.
        var evenOnly: Bool?
    }

    struct Sizes: Codable, Equatable {
        var aspectRatio: AspectRatioRange?
        var extra: [PixelSize]?
    }

    /// The base M1's external framebuffer limit, used for displays whose framebuffer doesn't
    /// report one (`Display.maxBackingSize`).
    static let fallbackBackingLimit = PixelSize(width: 6144, height: 4608)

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

    /// `defaultProfile(for:nativeSize:)` with the display's detected native size.
    static func defaultProfile(for display: Display) -> DisplayProfile? {
        defaultProfile(for: display, nativeSize: display.nativeSize)
    }

    /// A starting profile for a connected display: its detected native size and
    /// the exact-ratio sizes from the largest width the 2x backing store allows
    /// (at most the native width) down to two thirds of it, filtered to even sizes
    /// (`evenOnly: true`). The step keeps sizes at least 32 pixels apart if odd sizes
    /// are included, which also keeps the list short for fine ratios.
    /// Nil when the native size is unknown or too wide to have a size. `nativeSize` replaces the
    /// detected one, for a size the user entered.
    static func defaultProfile(for display: Display, nativeSize: PixelSize?) -> DisplayProfile? {
        guard let native = nativeSize else { return nil }
        let ratio = native.reducedRatio
        let ratioWidth = ratio.width
        let limit = display.backingLimit
        let largestK = min(native.width / ratioWidth, limit.width / 2 / ratioWidth, limit.height / 2 / ratio.height)
        let largestWidth = largestK * ratioWidth
        guard largestWidth > 0 else { return nil }

        let step = (32 + ratioWidth - 1) / ratioWidth
        let largest = largestWidth / ratioWidth
        let twoThirds = (2 * largestWidth + 3 * ratioWidth - 1) / (3 * ratioWidth)
        // The smallest k from two thirds up that still lands on the largest size.
        let smallest = largest - (largest - twoThirds) / step * step
        let range = AspectRatioRange(minWidth: smallest * ratioWidth, maxWidth: largestWidth, step: step, evenOnly: true)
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

    /// The aspect-ratio range's sizes, ascending. Empty without a range.
    func rangeSizes() throws -> [PixelSize] {
        guard let range = sizes?.aspectRatio else { return [] }
        guard let source = range.of ?? nativeSize else {
            throw ProfileError.missingAspectRatioSource(display: label)
        }
        if range.evenOnly == true {
            let native = nativeSize ?? source
            return PixelSize.aspectRatioSizes(of: source, minWidth: range.minWidth, maxWidth: range.maxWidth)
                .filter { $0.scalesEvenly(on: native) }
        }
        return PixelSize.aspectRatioSizes(of: source, minWidth: range.minWidth,
                                          maxWidth: range.maxWidth, step: range.step ?? 1)
    }

    /// Sizes in file order: `extra` first, then the aspect-ratio range; duplicates dropped, first kept.
    func resolvedSizes() throws -> [PixelSize] {
        let sizes = (sizes?.extra ?? []) + (try rangeSizes())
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

/// `evenOnly` is omitted unless true so existing configs and output stay unchanged.
extension DisplayProfile.AspectRatioRange: Codable {
    private enum CodingKeys: String, CodingKey {
        case of, minWidth, maxWidth, step, evenOnly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        of = try container.decodeIfPresent(PixelSize.self, forKey: .of)
        minWidth = try container.decode(UInt32.self, forKey: .minWidth)
        maxWidth = try container.decodeIfPresent(UInt32.self, forKey: .maxWidth)
        step = try container.decodeIfPresent(UInt32.self, forKey: .step)
        evenOnly = try container.decodeIfPresent(Bool.self, forKey: .evenOnly)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(of, forKey: .of)
        try container.encode(minWidth, forKey: .minWidth)
        try container.encodeIfPresent(maxWidth, forKey: .maxWidth)
        try container.encodeIfPresent(step, forKey: .step)
        if evenOnly == true {
            try container.encode(true, forKey: .evenOnly)
        }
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

/// Temporal dithering preference kept in force by the background watcher when set to `off`.
enum DitheringSetting: String, Codable, CaseIterable {
    case system
    case off

    /// Display name for the segmented control.
    var label: String {
        switch self {
        case .system: "System"
        case .off: "Off"
        }
    }
}

/// Top-level app settings stored alongside display profiles in `config.json`.
struct AppSettings: Equatable {
    var dithering: DitheringSetting = .system
}

extension AppSettings: Codable {
    private enum CodingKeys: String, CodingKey { case dithering }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dithering = try container.decodeIfPresent(DitheringSetting.self, forKey: .dithering) ?? .system
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(dithering, forKey: .dithering)
    }
}

/// The user's profiles and settings, stored as JSON.
struct ProfileConfig: Equatable {
    var version = 1
    var displays: [DisplayProfile]
    var settings = AppSettings()

    /// True when at least one background watcher job is enabled. Each future job adds one term.
    var hasEnabledJob: Bool {
        settings.dithering == .off
    }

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
            throw ProfileError.invalidConfig("\(url.lastPathComponent): \(error.configDescription)")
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
    private enum CodingKeys: String, CodingKey { case version, displays, settings }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        displays = try container.decode([DisplayProfile].self, forKey: .displays)
        settings = try container.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(displays, forKey: .displays)
        if settings != AppSettings() {
            try container.encode(settings, forKey: .settings)
        }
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
        let problem = missingKey == nil ? context.problem : "missing value"
        return path.isEmpty ? problem : "\(path): \(problem)"
    }
}

private extension DecodingError.Context {
    /// What went wrong. For malformed JSON that is the parser's message, which says where
    /// ("Unexpected character 'n' around line 1, column 4."), not the generic debug text.
    var problem: String {
        let parserMessage = (underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
        return parserMessage ?? debugDescription
    }
}
