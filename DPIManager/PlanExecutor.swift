import Foundation

enum PlanError: LocalizedError {
    case notAPropertyList(display: String)
    case mismatchedIDs(display: String)

    var errorDescription: String? {
        switch self {
        case .notAPropertyList(let display):
            "\(display): the override isn't a property list dictionary. Nothing was changed."
        case .mismatchedIDs(let display):
            "\(display): the override's DisplayVendorID or DisplayProductID belongs to another display. Nothing was changed."
        }
    }
}

/// The lines `PlanExecutor.execute` returns (and `DPIManager apply` prints): one definition
/// for writing and reading them.
enum PlanLog {
    enum Entry: Equatable {
        case wrote(String)
        case removed(String)
        case backedUp(String, to: String)
        case displayResolutionEnabled
    }

    static let displayResolutionEnabled = "DisplayResolutionEnabled set to true"

    static func wrote(_ path: String) -> String { "wrote \(path)" }
    static func removed(_ path: String) -> String { "removed \(path)" }
    static func backedUp(_ path: String, to backup: String) -> String { "backed up \(path) to \(backup)" }

    /// The entry a line describes, or nil for any other line. Paths may contain spaces and " to ".
    /// A backed-up file is always `.../DisplayProductID-<hex>` (see `DisplayOverride.fileURL`),
    /// so its path ends at the first " to " after such a name.
    static func parse(_ line: String) -> Entry? {
        if line == displayResolutionEnabled { return .displayResolutionEnabled }
        if let path = line.removingPrefix("wrote ") { return .wrote(path) }
        if let path = line.removingPrefix("removed ") { return .removed(path) }
        if let match = line.wholeMatch(of: #/backed up (?<path>.*?DisplayProductID-[0-9a-f]+) to (?<backup>.+)/#) {
            return .backedUp(String(match.path), to: String(match.backup))
        }
        return nil
    }
}

private extension String {
    func removingPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}

/// What an install changed, read back from the executor's log.
struct PlanResult: Equatable {
    var written: [String] = []
    var removed: [String] = []
    /// Where the previous files were copied to.
    var backups: [String] = []
    var enabledDisplayResolution = false
}

extension PlanResult {
    init(log: [String]) {
        for case let entry? in log.map(PlanLog.parse) {
            switch entry {
            case .wrote(let path): written.append(path)
            case .removed(let path): removed.append(path)
            case .backedUp(_, let backup): backups.append(backup)
            case .displayResolutionEnabled: enabledDisplayResolution = true
            }
        }
    }
}

/// Carries out an `InstallPlan`: the only code that changes the overrides folder.
/// Runs as root in the app (`DPIManager apply`), and against temp folders in tests.
struct PlanExecutor {
    var root = DisplayOverride.overridesRoot
    var backupsRoot = Self.defaultBackupsRoot
    var windowServerPreferencesPath = WindowServerPreferences.path
    var now: () -> Date = Date.init

    static let defaultBackupsRoot = URL(fileURLWithPath: "/Library/Application Support", isDirectory: true)
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "DPIManager", isDirectory: true)
        .appendingPathComponent("Backups", isDirectory: true)

    /// Checks every action before changing anything, then backs up, writes and removes.
    /// Returns one line per change.
    func execute(_ plan: InstallPlan) throws -> [String] {
        try plan.actions.forEach(Self.validate)

        var log: [String] = []
        var backups = Backups(root: backupsRoot, overridesRoot: root, date: now())
        for action in plan.actions {
            switch action {
            case let .write(vendorID, productID, contents):
                let file = DisplayOverride.fileURL(vendorID: vendorID, productID: productID, root: root)
                try backups.save(file, log: &log)
                try write(contents, to: file)
                log.append(PlanLog.wrote(file.path))
            case let .remove(vendorID, productID):
                let file = DisplayOverride.fileURL(vendorID: vendorID, productID: productID, root: root)
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                try backups.save(file, log: &log)
                try FileManager.default.removeItem(at: file)
                log.append(PlanLog.removed(file.path))
                try removeIfEmpty(file.deletingLastPathComponent())
            }
        }
        if plan.enableDisplayResolution {
            try WindowServerPreferences.enableDisplayResolution(path: windowServerPreferencesPath)
            log.append(PlanLog.displayResolutionEnabled)
        }
        return log
    }

    /// A write must be a plist dictionary, and any IDs in it must be the action's own.
    private static func validate(_ action: InstallPlan.Action) throws {
        guard case let .write(vendorID, productID, contents) = action else { return }
        let display = DisplayModelID(vendorID: vendorID, productID: productID).modelIDDescription
        guard let plist = try? PropertyListSerialization.propertyList(from: contents, format: nil) as? [String: Any] else {
            throw PlanError.notAPropertyList(display: display)
        }
        for (key, id) in [("DisplayVendorID", vendorID), ("DisplayProductID", productID)] {
            if let value = plist[key], (value as? NSNumber)?.uint32Value != id {
                throw PlanError.mismatchedIDs(display: display)
            }
        }
    }

    private func write(_ contents: Data, to file: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o755])
        try contents.write(to: file, options: .atomic)
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o644]
        if geteuid() == 0 {
            attributes[.ownerAccountID] = 0
            attributes[.groupOwnerAccountID] = 0
        }
        try manager.setAttributes(attributes, ofItemAtPath: file.path)
    }

    private func removeIfEmpty(_ directory: URL) throws {
        if try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty {
            try FileManager.default.removeItem(at: directory)
        }
    }
}

/// One timestamped backup folder per run, made when the first file needs it.
/// Files keep their path relative to the overrides root.
private struct Backups {
    let root: URL
    let overridesRoot: URL
    let date: Date
    private var folder: URL?

    init(root: URL, overridesRoot: URL, date: Date) {
        self.root = root
        self.overridesRoot = overridesRoot
        self.date = date
    }

    /// Copies `file` into the backup folder if it exists.
    mutating func save(_ file: URL, log: inout [String]) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let relativePath = file.path.dropFirst(overridesRoot.path.count + 1)
        let backup = try makeFolder().appendingPathComponent(String(relativePath))
        try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: backup)
        log.append(PlanLog.backedUp(file.path, to: backup.path))
    }

    /// `yyyyMMdd-HHmmss` in local time, then `-2`, `-3`, … if a run in the same second already made one.
    private mutating func makeFolder() throws -> URL {
        if let folder { return folder }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: date)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var candidate = root.appendingPathComponent(stamp, isDirectory: true)
        var suffix = 1
        // createDirectory without intermediates fails if the folder exists, so two runs can't share one.
        while (try? FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)) == nil {
            suffix += 1
            guard suffix < 1000 else { throw CocoaError(.fileWriteFileExists) }
            candidate = root.appendingPathComponent("\(stamp)-\(suffix)", isDirectory: true)
        }
        folder = candidate
        return candidate
    }
}
