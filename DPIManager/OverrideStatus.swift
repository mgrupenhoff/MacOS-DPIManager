import Foundation

/// How a display's installed override file compares with what its profile generates.
struct OverrideStatus: Equatable {
    enum State: String { case missing, identical, different, unreadable }

    let fileURL: URL
    let state: State
    /// What would change, one line each. Empty unless `state` is `.different`; for `.unreadable`, the one line that says why.
    let changes: [String]

    /// Reads the installed file; never writes anything.
    static func check(_ profile: DisplayProfile, root: URL = DisplayOverride.overridesRoot) throws -> OverrideStatus {
        let fileURL = DisplayOverride.fileURL(for: profile, root: root)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return OverrideStatus(fileURL: fileURL, state: .missing, changes: [])
        }
        let installed = try Data(contentsOf: fileURL)
        let wanted = try profile.fileContents()
        let changes: [String]
        do {
            changes = try profile.raw == nil ? generatedChanges(installed: installed, wanted: wanted)
                                             : rawChanges(installed: installed, wanted: wanted)
        } catch {
            // Not an error to throw: an install still replaces a corrupt file.
            return OverrideStatus(fileURL: fileURL, state: .unreadable,
                                  changes: ["The installed file doesn't parse (\(error.localizedDescription))"])
        }
        return OverrideStatus(fileURL: fileURL, state: changes.isEmpty ? .identical : .different, changes: changes)
    }

    /// A verbatim file is compared as text with all whitespace removed.
    static func rawChanges(installed: Data, wanted: Data) -> [String] {
        func squeezed(_ data: Data) -> String { String(decoding: data, as: UTF8.self).filter { !$0.isWhitespace } }
        return squeezed(installed) == squeezed(wanted) ? [] : ["contents differ (verbatim file; compare by hand)"]
    }

    /// Both files are parsed, so formatting and the order of `scale-resolutions` don't matter.
    private static func generatedChanges(installed: Data, wanted: Data) throws -> [String] {
        let installedPlist = try parse(installed)
        let wantedPlist = try parse(wanted)

        return Set(installedPlist.keys).union(wantedPlist.keys).sorted().flatMap { key -> [String] in
            let old = installedPlist[key], new = wantedPlist[key]
            if let oldEntries = old as? [Data], let newEntries = new as? [Data] {
                let removed = Set(oldEntries).subtracting(newEntries).sorted { $0.lexicographicallyPrecedes($1) }
                let added = Set(newEntries).subtracting(oldEntries).sorted { $0.lexicographicallyPrecedes($1) }
                return removed.map { "- \(text($0))" } + added.map { "+ \(text($0))" }
            }
            return keyChange(key, installed: old, wanted: new).map { [$0] } ?? []
        }
    }

    /// `key: old -> new`, or nil when the two values are equal.
    static func keyChange(_ key: String, installed: Any?, wanted: Any?) -> String? {
        (installed as? NSObject) == (wanted as? NSObject) ? nil : "\(key): \(text(installed)) -> \(text(wanted))"
    }

    static func parse(_ data: Data) throws -> [String: Any] {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let dictionary = plist as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt, userInfo: [NSLocalizedDescriptionKey: "not a dictionary"])
        }
        return dictionary
    }

    /// `WxH` for a size entry, plus the remaining bytes as hex when it has flags:
    /// `3200x1800 +0000000900200000`.
    private static func text(_ data: Data) -> String {
        guard data.count >= 8 else { return data.map { String(format: "%02x", $0) }.joined() }
        let words = DisplayOverride.bigEndianWords(data.prefix(8))
        let size = "\(words[0])x\(words[1])"
        let flags = data.dropFirst(8).map { String(format: "%02x", $0) }.joined()
        return flags.isEmpty ? size : "\(size) +\(flags)"
    }

    private static func text(_ value: Any?) -> String {
        switch value {
        case nil: "nil"
        case let data as Data: text(data)
        case let value?: "\(value)"
        }
    }
}
