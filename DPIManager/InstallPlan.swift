import Foundation

/// The changes an install makes, worked out without privileges and carried out
/// as root by `PlanExecutor`. Displays are named by their IDs, never by path, so
/// the root side derives every path itself.
struct InstallPlan: Codable, Equatable {
    enum Action: Codable, Equatable {
        case write(vendorID: UInt32, productID: UInt32, contents: Data)
        case remove(vendorID: UInt32, productID: UInt32)
    }

    var actions: [Action] = []
    /// Set WindowServer's `DisplayResolutionEnabled` to true.
    var enableDisplayResolution = false

    var isEmpty: Bool { actions.isEmpty && !enableDisplayResolution }

    /// Writes every profile whose installed file is missing or different; identical ones are skipped.
    static func install(_ profiles: [DisplayProfile], root: URL = DisplayOverride.overridesRoot,
                        displayResolutionEnabled: Bool?) throws -> InstallPlan {
        let actions = try profiles.compactMap { profile -> Action? in
            guard try OverrideStatus.check(profile, root: root).state != .identical else { return nil }
            return .write(vendorID: profile.vendorID, productID: profile.productID, contents: try profile.fileContents())
        }
        return InstallPlan(actions: actions, enableDisplayResolution: displayResolutionEnabled != true)
    }
}

/// WindowServer's `DisplayResolutionEnabled` switch, a legacy setting that
/// DPIManager has always turned on alongside its overrides.
enum WindowServerPreferences {
    static let path = "/Library/Preferences/com.apple.windowserver"
    private static let key = "DisplayResolutionEnabled"

    /// Nil when unset. An absolute path is a valid preferences domain, so no `defaults` process
    /// is needed. Read as an app value: the user/host-specific lookup keeps returning what it
    /// first read, even after another process (`defaults`, the root `apply`) changes the file.
    static func displayResolutionEnabled(path: String = path) -> Bool? {
        CFPreferencesCopyAppValue(key as CFString, path as CFString) as? Bool
    }

    /// Uses `defaults`, which has always worked for this file, and accepts any plist path (for tests).
    static func enableDisplayResolution(path: String = path) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["write", path, key, "-bool", "YES"]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "defaults couldn't set \(key) in \(path)."])
        }
    }
}
