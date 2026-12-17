import Foundation

/// What installing a profile would change, in "looks like" sizes: a one-line
/// summary and the grouped details behind it. Reads the installed file; never writes anything.
struct OverridePreview: Equatable {
    struct Group: Equatable {
        let title: String
        let lines: [String]
    }

    let summary: String
    let groups: [Group]

    /// The whole preview as plain text, for copying.
    var plainText: String {
        guard !groups.isEmpty else { return summary }
        let sections = groups.map { ([$0.title] + $0.lines).joined(separator: "\n") }
        return ([summary] + sections).joined(separator: "\n\n")
    }

    /// Throws when the installed file can't be read or parsed.
    static func make(draft: DisplayProfile, nativeSize: PixelSize?,
                     root: URL = DisplayOverride.overridesRoot,
                     displayResolutionEnabled: Bool?) throws -> OverridePreview {
        let fileURL = DisplayOverride.fileURL(for: draft, root: root)
        let hiDPI = hiDPIParts(displayResolutionEnabled)

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            let create: Part
            if draft.raw == nil {
                create = .createOverride(sizes: try draft.override().sizes.count)
            } else {
                _ = try draft.fileContents()
                create = .createFile
            }
            return OverridePreview(summary: summary([create] + hiDPI), groups: [])
        }
        // Validate the draft before reading the installed file so callers can tell
        // an invalid draft (ProfileError) apart from an unreadable installed file.
        let change: Change
        if draft.raw == nil {
            let wanted = try draft.override()
            change = try generatedChange(wanted, installed: try Data(contentsOf: fileURL), nativeSize: nativeSize)
        } else {
            let wanted = try draft.fileContents()
            change = rawChange(wanted, installed: try Data(contentsOf: fileURL))
        }
        let parts = change.parts + hiDPI
        return OverridePreview(summary: summary(parts), groups: change.groups)
    }

    /// Fallback preview when the draft is valid but the installed file can't be read or parsed.
    static func unreadableInstalledFile(displayResolutionEnabled: Bool?) -> OverridePreview {
        OverridePreview(summary: summary([.replaceUnreadableFile] + hiDPIParts(displayResolutionEnabled)), groups: [])
    }

    /// Unset counts as off, as in `InstallPlan.install`.
    private static func hiDPIParts(_ displayResolutionEnabled: Bool?) -> [Part] {
        displayResolutionEnabled == true ? [] : [.turnOnHiDPI]
    }

    private enum Part {
        case createFile, createOverride(sizes: Int), replaceFile, replaceUnreadableFile
        case add(Int), remove(Int), changeSizes(Int), changeOther(Int)
        case turnOnHiDPI
    }

    private struct Change {
        var parts: [Part]
        var groups: [Group]
    }

    private struct VariantChange: Hashable {
        let removed: Set<DisplayOverride.Variant>
        let added: Set<DisplayOverride.Variant>
    }

    private static func rawChange(_ wanted: Data, installed: Data) -> Change {
        let lines = OverrideStatus.rawChanges(installed: installed, wanted: wanted)
        let groups = lines.isEmpty ? [] : [Group(title: "Changes", lines: lines)]
        return Change(parts: lines.isEmpty ? [] : [.replaceFile], groups: groups)
    }

    /// One entry of `scale-resolutions`, as a looks-like size and the variant that makes it.
    private struct SizedEntry: Hashable {
        let size: PixelSize
        let variant: DisplayOverride.Variant

        /// An installed entry belongs to the draft size it equals at one of the draft's scales.
        /// Otherwise it is 1x when it is also the half of another entry (a 2x entry's size), else
        /// 2x when its sides are even, else 1x. So 1x entries never become smaller sizes.
        /// Known edge: a differing entry that matches both 2x of S and 1x of 2S (both in the draft)
        /// is taken as whichever size comes first in `draft.sizes` (2x of S when S precedes 2S).
        static func classify(pixels: PixelSize, flags: [UInt32], draft: DisplayOverride, halves: Set<PixelSize>) -> SizedEntry {
            let match = draft.sizes.lazy.flatMap { size in draft.variants.map { (size: size, scale: $0.scale) } }
                .first { $0.size.width * $0.scale == pixels.width && $0.size.height * $0.scale == pixels.height }
            if let match {
                return SizedEntry(size: match.size, variant: .init(scale: match.scale, flags: flags))
            }
            if let half = pixels.halved, !halves.contains(pixels) {
                return SizedEntry(size: half, variant: .init(scale: 2, flags: flags))
            }
            return SizedEntry(size: pixels, variant: .init(scale: 1, flags: flags))
        }
    }

    /// A size counts once however many entries it has; kept sizes whose entries change
    /// are counted separately from non-`scale-resolutions` keys.
    private static func generatedChange(_ wanted: DisplayOverride, installed: Data,
                                        nativeSize: PixelSize?) throws -> Change {
        let installedPlist = try OverrideStatus.parse(installed)
        let installedDecoded = try DisplayOverride.decodeScaleResolutions(in: installedPlist)
        let installedData = Set(installedDecoded.map(\.data))
        let wantedPairs = wanted.sizes.flatMap { size in
            wanted.variants.map { variant in
                (entry: SizedEntry(size: size, variant: variant),
                 data: DisplayOverride.scaleResolutionEntry(size: size, variant: variant))
            }
        }
        let wantedData = Set(wantedPairs.map(\.data))

        let halves = Set(installedDecoded.compactMap(\.entry.pixels.halved))
        let installedOnly = Set(installedDecoded.filter { !wantedData.contains($0.data) }.map {
            SizedEntry.classify(pixels: $0.entry.pixels, flags: $0.entry.flags, draft: wanted, halves: halves)
        })
        let wantedOnly = Set(wantedPairs.filter { !installedData.contains($0.data) }.map(\.entry))

        let satisfiedSizes = wantedPairs.filter { installedData.contains($0.data) }.map(\.entry.size)
        let keptSizes = Set(wanted.sizes).intersection(Set(satisfiedSizes).union(installedOnly.map(\.size)))
        let addedSizes = Set(wantedOnly.map(\.size)).subtracting(keptSizes)
        let removedSizes = Set(installedOnly.map(\.size)).subtracting(keptSizes)
        let changedSizes = Set(installedOnly.union(wantedOnly).map(\.size)).intersection(keptSizes)
        let keyLines = keyChanges(installedPlist, wanted.propertyList)

        let parts: [Part] = [
            addedSizes.isEmpty ? nil : .add(addedSizes.count),
            removedSizes.isEmpty ? nil : .remove(removedSizes.count),
            changedSizes.isEmpty ? nil : .changeSizes(changedSizes.count),
            keyLines.isEmpty ? nil : .changeOther(keyLines.count),
        ].compactMap { $0 }

        let groups: [Group] = [
            addedSizes.isEmpty ? nil : Group(title: "Added sizes (\(addedSizes.count))",
                                             lines: sorted(addedSizes).map { $0.displayText(native: nativeSize) }),
            removedSizes.isEmpty ? nil : Group(title: "Removed sizes (\(removedSizes.count))",
                                               lines: sorted(removedSizes).map { $0.displayText(native: nativeSize) }),
            changedSizes.isEmpty ? nil : Group(title: "Changed sizes (\(changedSizes.count))",
                                               lines: changedSizeLines(changedSizes, installedOnly: installedOnly,
                                                                       wantedOnly: wantedOnly, nativeSize: nativeSize)),
            keyLines.isEmpty ? nil : Group(title: "Other settings (\(keyLines.count))", lines: keyLines),
        ].compactMap { $0 }

        return Change(parts: parts, groups: groups)
    }

    /// Groups kept sizes that share the same removed/added variants into one block each:
    /// "21 sizes from A to B each lose:", the variants, then every size with its annotation.
    private static func changedSizeLines(_ sizes: Set<PixelSize>,
                                         installedOnly: Set<SizedEntry>,
                                         wantedOnly: Set<SizedEntry>,
                                         nativeSize: PixelSize?) -> [String] {
        let removedBySize = Dictionary(grouping: installedOnly, by: \.size).mapValues { Set($0.map(\.variant)) }
        let addedBySize = Dictionary(grouping: wantedOnly, by: \.size).mapValues { Set($0.map(\.variant)) }
        let byChange = Dictionary(grouping: sizes) { size in
            VariantChange(removed: removedBySize[size] ?? [], added: addedBySize[size] ?? [])
        }
        let blocks = byChange.map { (change: $0.key, sizes: sorted($0.value)) }
            .sorted { ($0.sizes[0].width, $0.sizes[0].height) < ($1.sizes[0].width, $1.sizes[0].height) }

        return blocks.flatMap { block -> [String] in
            let sizes = block.sizes
            let isOne = sizes.count == 1
            let subject = isOne ? sizes[0].displayText
                : "\(sizes.count) sizes from \(sizes[0].displayText) to \(sizes[sizes.count - 1].displayText) each"
            let removed = sorted(block.change.removed).map { "  − \($0.label)" }
            let added = sorted(block.change.added).map { "  + \($0.label)" }
            let lose = isOne ? "loses" : "lose", gain = isOne ? "gains" : "gain"
            let changeLines: [String]
            switch (removed.isEmpty, added.isEmpty) {
            case (false, false): changeLines = ["\(subject) \(lose):"] + removed + ["and \(gain):"] + added
            case (false, true): changeLines = ["\(subject) \(lose):"] + removed
            default: changeLines = ["\(subject) \(gain):"] + added
            }
            let sizeLines = [isOne ? "Size:" : "The \(sizes.count) sizes:"]
                + sizes.map { "  \($0.displayText(native: nativeSize))" }
            return changeLines + sizeLines
        }
    }

    private static func sorted(_ sizes: some Sequence<PixelSize>) -> [PixelSize] {
        sizes.sorted { ($0.width, $0.height) < ($1.width, $1.height) }
    }

    private static func sorted(_ variants: some Sequence<DisplayOverride.Variant>) -> [DisplayOverride.Variant] {
        func key(_ variant: DisplayOverride.Variant) -> [UInt32] { [variant.scale] + variant.flags }
        return variants.sorted { key($0).lexicographicallyPrecedes(key($1)) }
    }

    /// `key: old -> new` for every key but `scale-resolutions` whose value differs.
    private static func keyChanges(_ installed: [String: Any], _ wanted: [String: Any]) -> [String] {
        Set(installed.keys).union(wanted.keys).subtracting(["scale-resolutions"]).sorted().compactMap {
            OverrideStatus.keyChange($0, installed: installed[$0], wanted: wanted[$0])
        }
    }

    /// "Will add 20 sizes, remove 1", else an English list: "Will A", "Will A and B", "Will A, B, and C".
    private static func summary(_ parts: [Part]) -> String {
        guard !parts.isEmpty else { return "Up to date" }
        let hasAdd: Bool
        if case .add? = parts.first { hasAdd = true } else { hasAdd = false }
        let phrases = parts.map { phrase($0, afterAdd: hasAdd) }
        if parts.count == 2, case .add = parts[0], case .remove = parts[1] { return "Will \(phrases[0]), \(phrases[1])" }
        switch phrases.count {
        case 1: return "Will \(phrases[0])"
        case 2: return "Will \(phrases[0]) and \(phrases[1])"
        default: return "Will \(phrases.dropLast().joined(separator: ", ")), and \(phrases.last!)"
        }
    }

    private static func phrase(_ part: Part, afterAdd: Bool) -> String {
        switch part {
        case .createFile: "create the override file"
        case .createOverride(let sizes): "create an override with \(sizes.counted("size"))"
        case .replaceFile: "replace the override file"
        case .replaceUnreadableFile: "replace the unreadable override file"
        case .add(let sizes): "add \(sizes.counted("size"))"
        case .remove(let sizes): afterAdd ? "remove \(sizes)" : "remove \(sizes.counted("size"))"
        case .changeSizes(let sizes): "change \(sizes.counted("size"))"
        case .changeOther(let settings): "change \(settings.counted("other setting"))"
        case .turnOnHiDPI: "turn on HiDPI support"
        }
    }
}

extension DisplayOverride {
    /// The pixel sizes of the `scale-resolutions` entries in an installed override file. macOS builds
    /// a mode on each entry's pixels (a HiDPI one at half the size when it can), so a mode whose
    /// backing pixels are in this set comes from the file. Empty when the file has no
    /// `scale-resolutions` key; throws when the file or any entry is malformed.
    static func entryPixelSizes(inFile data: Data) throws -> Set<PixelSize> {
        let plist = try OverrideStatus.parse(data)
        return Set(try decodeScaleResolutions(in: plist).map(\.entry.pixels))
    }

    /// Every `scale-resolutions` entry in `plist` with its decoded pixel size and flag words.
    fileprivate static func decodeScaleResolutions(
        in plist: [String: Any]
    ) throws -> [(data: Data, entry: (pixels: PixelSize, flags: [UInt32]))] {
        guard let rawValue = plist["scale-resolutions"] else { return [] }
        guard let raw = rawValue as? [Data] else {
            throw CocoaError(.propertyListReadCorrupt, userInfo: [NSLocalizedDescriptionKey:
                "the installed file has a malformed scale-resolutions entry."])
        }
        return try raw.map { (data: $0, entry: try decodeScaleResolution($0)) }
    }

    /// The pixel size and flag words of a `scale-resolutions` entry.
    fileprivate static func decodeScaleResolution(_ data: Data) throws -> (pixels: PixelSize, flags: [UInt32]) {
        let words = bigEndianWords(data)
        guard words.count >= 2, data.count == words.count * 4 else {
            throw CocoaError(.propertyListReadCorrupt, userInfo: [NSLocalizedDescriptionKey:
                "the installed file has a malformed scale-resolutions entry."])
        }
        return (PixelSize(width: words[0], height: words[1]), Array(words.dropFirst(2)))
    }
}
