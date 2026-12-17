import Foundation

/// A text output stream that writes to a file handle such as stdout or stderr.
struct FileHandleStream: TextOutputStream {
    private let handle: FileHandle

    init(_ handle: FileHandle) { self.handle = handle }

    func write(_ string: String) { handle.write(Data(string.utf8)) }
}

/// The read-only commands of the app binary:
///
///     DPIManager status [--config <path>]
///     DPIManager install --dry-run [--config <path>]
///     DPIManager default-profile [--config <path>]
enum CommandLineTool {
    static let commands: Set<String> = ["status", "install", "default-profile"]

    private static let usage = """
        usage: DPIManager status [--config <path>]
               DPIManager install --dry-run [--config <path>]
               DPIManager default-profile [--config <path>]
        """

    private static let usageError: Int32 = 64

    /// Runs `args` (the command and its options). Results go to `output`; errors and usage go to stderr.
    /// `config` and `displays` replace the config file and the connected displays (for tests).
    static func run(_ args: [String], config: ProfileConfig? = nil, root: URL = DisplayOverride.overridesRoot,
                    displays: [Display]? = nil, output: inout some TextOutputStream) -> Int32 {
        var errors = FileHandleStream(.standardError)
        guard let command = args.first, commands.contains(command),
              let options = Options(Array(args.dropFirst()), allowing: command == "install" ? ["--dry-run"] : []) else {
            print(usage, to: &errors)
            return usageError
        }
        if command == "install" && !options.dryRun {
            print("install is not available yet; use --dry-run", to: &errors)
            return 2
        }

        do {
            let config = try config ?? ProfileConfig.load(from: options.configURL ?? ProfileConfig.defaultURL)
            let displays = displays ?? DisplayManager.connectedDisplays()
            if command == "default-profile" {
                try printDefaultProfile(config: config, displays: displays, to: &output)
            } else {
                try printStatus(config: config, root: root, displays: displays, showChanges: command == "install", to: &output)
            }
            return 0
        } catch {
            print("error: \(error.localizedDescription)", to: &errors)
            return 1
        }
    }

    private struct Options {
        var configURL: URL?
        var dryRun = false

        /// Nil for an option that isn't known or allowed here, or a `--config` without a path.
        init?(_ args: [String], allowing allowed: Set<String>) {
            var args = args[...]
            while let option = args.popFirst() {
                switch option {
                case "--config":
                    guard let path = args.popFirst() else { return nil }
                    configURL = URL(fileURLWithPath: path)
                case "--dry-run" where allowed.contains(option):
                    dryRun = true
                default:
                    return nil
                }
            }
        }
    }

    private static func printStatus(config: ProfileConfig, root: URL, displays: [Display], showChanges: Bool,
                                    to output: inout some TextOutputStream) throws {
        for profile in config.displays {
            let status = try OverrideStatus.check(profile, root: root)
            print("override \(profile.label) \(status.state.rawValue) \(status.fileURL.path)", to: &output)
            if showChanges {
                status.changes.forEach { print("  \($0)", to: &output) }
            }
        }
        print("DisplayResolutionEnabled: \(displayResolutionEnabled ?? "unset")", to: &output)
        for display in displays where !display.isBuiltin {
            let hasProfile = config.profile(vendorID: display.vendorID, productID: display.productID) != nil
            print("connected \(display.name) \(display.modelIDDescription)"
                  + " \(hasProfile ? "has profile" : "no profile") current \(display.currentMode?.description ?? "unknown")",
                  to: &output)
        }
    }

    /// External displays without a profile yet, as a config to start from.
    private static func printDefaultProfile(config: ProfileConfig, displays: [Display],
                                            to output: inout some TextOutputStream) throws {
        let profiles = displays
            .filter { !$0.isBuiltin && config.profile(vendorID: $0.vendorID, productID: $0.productID) == nil }
            .compactMap(DisplayProfile.defaultProfile(for:))
        print(String(decoding: try ProfileConfig(displays: profiles).jsonData(), as: UTF8.self), to: &output)
    }

    /// WindowServer's switch, read from its preferences file (an absolute path is a valid
    /// preferences domain, so no `defaults` process is needed).
    private static var displayResolutionEnabled: String? {
        CFPreferencesCopyValue("DisplayResolutionEnabled" as CFString, "/Library/Preferences/com.apple.windowserver" as CFString,
                               kCFPreferencesAnyUser, kCFPreferencesCurrentHost).map { "\($0)" }
    }
}
