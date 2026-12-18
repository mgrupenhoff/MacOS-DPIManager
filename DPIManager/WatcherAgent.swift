import Foundation
import ServiceManagement

/// Errors reported while installing or updating the watcher LaunchAgent.
enum WatcherAgentError: LocalizedError, Equatable {
    case launchctlFailed(subcommand: String, status: Int32, output: String)

    var errorDescription: String? {
        switch self {
        case let .launchctlFailed(subcommand, status, output):
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "launchctl \(subcommand) failed with status \(status)." : trimmed
        }
    }
}

/// Manages the per-user LaunchAgent that runs the watcher helper (`DPIManagerWatcher watch`, see
/// `AppBundle`) while a background job is enabled.
/// Only builds launched from `/Applications/` or `<home>/Applications/` may write or load the plist;
/// any build may unload and remove it.
struct WatcherAgent {
    /// Everything `WatcherAgent` reads from or invokes on this Mac. Tests replace it with fakes.
    struct Environment {
        /// The app's bundle identifier.
        var bundleID: String
        /// The executable the LaunchAgent runs: the watcher helper's.
        var executablePath: String
        var homeDirectory: URL
        var uid: uid_t
        var launchctl: ([String]) -> (status: Int32, output: String)
        /// The plist's Login Items status. Turning the item off there doesn't mark the job
        /// disabled in launchd; only this reports it.
        var loginItemStatus: (URL) -> SMAppService.Status = { _ in .enabled }
        var sleep: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:)
        /// Starts a process in a session of its own and doesn't wait for it; false if it didn't start.
        var spawnDetached: ([String]) -> Bool = { _ in true }

        static var live: Environment {
            Environment(
                bundleID: AppBundle.bundleID ?? "com.munge.DPIManager",
                executablePath: AppBundle.helperExecutableURL(inApp: AppBundle.app.bundleURL).path,
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
                uid: getuid(),
                launchctl: WatcherAgent.runLaunchctl,
                loginItemStatus: SMAppService.statusForLegacyPlist(at:),
                sleep: Thread.sleep(forTimeInterval:),
                spawnDetached: WatcherAgent.spawnDetached
            )
        }
    }

    /// The LaunchAgent's current state on disk and in launchd.
    enum State: Equatable {
        case notInstalled
        case disabled
        case notRunning
        case running(pid: Int32)
    }

    /// What `reconcile(enabled:)` did.
    enum ReconcileResult: Equatable {
        case unchanged
        case installed
        case removed
        case skipped(String)
    }

    private static let unloadPollAttempts = 20
    private static let unloadPollInterval: TimeInterval = 0.1

    private let environment: Environment

    init(environment: Environment = .live) {
        self.environment = environment
    }

    /// The launchd job label, derived from the bundle identifier.
    var label: String { Self.label(bundleID: environment.bundleID) }

    static func label(bundleID: String) -> String { "\(bundleID).watcher" }

    /// The plist path under the user's `LaunchAgents` directory.
    var plistURL: URL {
        environment.homeDirectory.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// True only when the running executable is inside `/Applications/` or `<home>/Applications/`.
    /// Protects the user's real login item from debug, DerivedData, and test-host launches.
    var canInstall: Bool {
        guard environment.executablePath.hasPrefix("/") else { return false }
        let path = URL(fileURLWithPath: environment.executablePath).standardized.path
        let userApplications = environment.homeDirectory.standardized
            .appendingPathComponent("Applications", isDirectory: true).path + "/"
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApplications)
    }

    /// Encodes the LaunchAgent property list as XML. `AssociatedBundleIdentifiers` makes
    /// Login Items show the app's name and icon for the agent.
    static func plistData(bundleID: String, executablePath: String) throws -> Data {
        let plist: [String: Any] = [
            "Label": label(bundleID: bundleID),
            "AssociatedBundleIdentifiers": [bundleID],
            "ProgramArguments": [executablePath, "watch"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    /// Inspects the plist file and launchd to report the agent's current state.
    func state() -> State {
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return .notInstalled }
        if isDisabled() { return .disabled }
        let result = environment.launchctl(["print", serviceTarget])
        guard result.status == 0, let pid = Self.parsePID(from: result.output) else {
            return .notRunning
        }
        return .running(pid: pid)
    }

    /// Installs, updates, or removes the LaunchAgent so it matches `enabled`.
    func reconcile(enabled: Bool) throws -> ReconcileResult {
        if enabled {
            guard canInstall else {
                return .skipped("The background agent runs only from an Applications folder.")
            }
            if isDisabled() {
                return .unchanged
            }
            let desired = try Self.plistData(bundleID: environment.bundleID, executablePath: environment.executablePath)
            let loaded = isLoaded()
            if loaded, (try? Data(contentsOf: plistURL)) == desired {
                return .unchanged
            }
            if loaded {
                if try bootout() {
                    waitForUnload()
                }
            }
            try FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try desired.write(to: plistURL, options: .atomic)
            let bootstrap = environment.launchctl(["bootstrap", domain, plistURL.path])
            guard bootstrap.status == 0 else {
                throw WatcherAgentError.launchctlFailed(
                    subcommand: "bootstrap",
                    status: bootstrap.status,
                    output: bootstrap.output
                )
            }
            return .installed
        }

        let loaded = isLoaded()
        if loaded {
            try bootout()
        }
        let hadPlist = FileManager.default.fileExists(atPath: plistURL.path)
        if hadPlist {
            try FileManager.default.removeItem(at: plistURL)
        }
        return (loaded || hadPlist) ? .removed : .unchanged
    }

    /// Unloads the agent and loads its plist again, from a process in its own session so it outlives
    /// the watcher it stops. Used by the watcher after an upgrade: loading the plist makes macOS
    /// accept the new build's code signature, while launchd's restart of the loaded job fails its
    /// launch constraint once. Returns false if the process didn't start.
    func reload() -> Bool {
        environment.spawnDetached(reloadCommand)
    }

    /// The command `reload()` runs. `bootstrap` is retried while launchd finishes the unload.
    var reloadCommand: [String] {
        let script = #"/bin/launchctl bootout "$1"; for _ in 1 2 3 4 5 6 7 8 9 10; do /bin/launchctl bootstrap "$2" "$3" && exit 0; sleep 0.5; done; exit 1"#
        return ["/bin/sh", "-c", script, "sh", serviceTarget, domain, plistURL.path]
    }

    /// Deletes the plist file without calling `launchctl`. Used by the watcher itself before exiting.
    func removePlist() {
        try? FileManager.default.removeItem(at: plistURL)
    }

    private var domain: String { "gui/\(environment.uid)" }
    private var serviceTarget: String { "\(domain)/\(label)" }

    /// Unloads the service from launchd, tolerating "already not loaded" (exit 3 / 113).
    /// Returns true if launchd performed an unload (exit 0), or false if it was already unloaded.
    @discardableResult
    private func bootout() throws -> Bool {
        let result = environment.launchctl(["bootout", serviceTarget])
        if result.status == 0 { return true }
        if result.status == 3 || result.status == 113 { return false }
        throw WatcherAgentError.launchctlFailed(
            subcommand: "bootout",
            status: result.status,
            output: result.output
        )
    }

    private func waitForUnload() {
        for _ in 0..<Self.unloadPollAttempts {
            if !isLoaded() { return }
            environment.sleep(Self.unloadPollInterval)
        }
    }

    private func isLoaded() -> Bool {
        environment.launchctl(["print", serviceTarget]).status == 0
    }

    /// Off in Login Items, or disabled in launchd (`launchctl disable`).
    private func isDisabled() -> Bool {
        if environment.loginItemStatus(plistURL) == .requiresApproval { return true }
        let result = environment.launchctl(["print-disabled", domain])
        guard result.status == 0 else { return false }
        let quotedLabel = "\"\(label)\""
        return result.output.split(whereSeparator: \.isNewline).contains { line in
            let parts = line.split(separator: "=>", maxSplits: 1)
            guard parts.count == 2 else { return false }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            return key == quotedLabel && (value == "disabled" || value == "true")
        }
    }

    private static func parsePID(from output: String) -> Int32? {
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces) == "pid",
                  let pid = Int32(parts[1].trimmingCharacters(in: .whitespaces)),
                  pid > 0 else {
                continue
            }
            return pid
        }
        return nil
    }

    private static func spawnDetached(_ command: [String]) -> Bool {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var arguments = command.map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        return posix_spawn(&pid, command[0], nil, &attributes, &arguments, environ) == 0
    }

    private static func runLaunchctl(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        // Read before waiting, so a full pipe can't stall the child.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
