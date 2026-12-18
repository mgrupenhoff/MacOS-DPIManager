import AppKit
import os

/// One thing the watcher keeps in force. It runs after every display change, reads the current
/// state and changes only what differs from `config`.
protocol WatcherJob {
    func run(_ config: ProfileConfig)
}

/// Turns temporal dithering off on every framebuffer while the setting is `off`; `system` leaves it alone.
struct DitheringJob: WatcherJob {
    var environment: Dithering.Environment
    var log: (String) -> Void

    func run(_ config: ProfileConfig) {
        guard config.settings.dithering == .off else { return }
        for change in Dithering.apply(enabled: false, environment: environment) {
            let framebuffer = "\(change.framebuffer.kind) framebuffer 0x\(String(change.framebuffer.registryID, radix: 16))"
            if change.result == KERN_SUCCESS {
                log("Turned dithering off on the \(framebuffer).")
            } else {
                log("Couldn't turn dithering off on the \(framebuffer): \(String(cString: mach_error_string(change.result))).")
            }
        }
    }
}

/// What the watcher does after a run.
enum WatcherRun: Equatable {
    case continueWatching
    case exit(Int32)
}

/// What became of the watcher's executable after it was deleted, renamed or revoked.
enum ExecutableChange: Equatable {
    /// A new executable appeared at the same path: an upgrade.
    case replaced
    /// None appeared in time: the app was moved or uninstalled.
    case removed
}

/// Runs `action` once, `delay` after the last of a burst of signals, with the distinct reasons
/// signaled since the previous run in the order they first came. Safe to signal from any thread;
/// `action` runs on `queue`.
final class Debouncer: @unchecked Sendable {
    private let delay: TimeInterval
    private let queue: DispatchQueue
    private let action: ([String]) -> Void
    // Touched only on `queue`.
    private var pending: DispatchWorkItem?
    private var reasons: [String] = []

    init(delay: TimeInterval, queue: DispatchQueue = .main, action: @escaping ([String]) -> Void) {
        self.delay = delay
        self.queue = queue
        self.action = action
    }

    /// Starts the delay over, remembering `reason` for the next run.
    func signal(_ reason: String) {
        queue.async { [self] in
            if !reasons.contains(reason) {
                reasons.append(reason)
            }
            pending?.cancel()
            let work = DispatchWorkItem { [self] in
                let signaled = reasons
                reasons = []
                pending = nil
                action(signaled)
            }
            pending = work
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }
}

/// The `watch` command: the long-running process the LaunchAgent starts. It runs the jobs at start
/// and after display changes settle, rereading `config.json` each time, and exits when no job is
/// enabled or its executable goes away.
enum Watcher {
    /// Quiet time after the last display event before the jobs run.
    static let debounceDelay: TimeInterval = 1
    /// `EX_TEMPFAIL`: launchd restarts the watcher (`KeepAlive` on unsuccessful exit). The fallback
    /// when reloading the agent after an upgrade doesn't stop this watcher.
    static let restartExitCode: Int32 = 75
    /// How long after a new executable appears the watcher reloads the agent, so an installer
    /// that copies files one at a time can finish the bundle.
    static let replacementSettleDelay: TimeInterval = 3
    /// How long the reload has to stop this watcher before it exits on its own.
    static let reloadTimeout: TimeInterval = 30

    /// Loads `config.json` for a run, rereading it every time so edits apply without a restart.
    /// Unlike `ProfileConfig.load`, a missing file is an error rather than an empty config: the owner
    /// may be re-linking dotfiles, and an empty config would make the watcher remove itself.
    static func loadConfig(from url: URL) throws -> ProfileConfig {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path])
        }
        return try ProfileConfig.load(from: url)
    }

    /// One run: skips it when the config doesn't load, removes the plist and asks to exit when no
    /// job is enabled, else runs every job in order.
    static func runOnce(loadConfig: () throws -> ProfileConfig, jobs: [any WatcherJob],
                        removePlist: () -> Void, log: (String) -> Void) -> WatcherRun {
        let config: ProfileConfig
        do {
            config = try loadConfig()
        } catch {
            log("Skipped the run, the config didn't load: \(error.localizedDescription)")
            return .continueWatching
        }
        guard config.hasEnabledJob else {
            removePlist()
            log("No job is enabled; removed the agent plist, exiting.")
            return .exit(0)
        }
        jobs.forEach { $0.run(config) }
        return .continueWatching
    }

    /// Polls for an executable at `path`, up to `attempts` times `interval` apart.
    static func waitForExecutable(at path: String, attempts: Int = 30, interval: TimeInterval = 1,
                                  exists: (String) -> Bool, sleep: (TimeInterval) -> Void) -> ExecutableChange {
        for _ in 0..<attempts {
            if exists(path) {
                return .replaced
            }
            sleep(interval)
        }
        return .removed
    }

    /// Runs the watcher until it exits. Must be called on the main thread.
    static func run() -> Never {
        let environment = WatcherAgent.Environment.live
        let agent = WatcherAgent(environment: environment)
        let logger = Logger(subsystem: environment.bundleID, category: "watcher")
        let log: (String) -> Void = { logger.notice("\($0, privacy: .public)") }
        let jobs = Self.jobs(log: log)

        func runJobs(trigger: String) {
            log("Running (\(trigger)).")
            let result = runOnce(loadConfig: { try loadConfig(from: ProfileConfig.defaultURL) }, jobs: jobs,
                                 removePlist: agent.removePlist, log: log)
            if case .exit(let code) = result {
                exit(code)
            }
        }

        log("Started \(environment.executablePath).")
        let appDelegate = MainActor.assumeIsolated {
            let appDelegate = QuitGuard(log: log)
            NSApplication.shared.delegate = appDelegate
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            return appDelegate
        }
        runJobs(trigger: "start")

        let debouncer = Debouncer(delay: debounceDelay) { reasons in
            runJobs(trigger: reasons.joined(separator: ", "))
        }
        let registration = CGDisplayRegisterReconfigurationCallback({ _, flags, userInfo in
            guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
            Unmanaged<Debouncer>.fromOpaque(userInfo).takeUnretainedValue().signal("display reconfigured")
        }, Unmanaged.passUnretained(debouncer).toOpaque())
        if registration != .success {
            log("Couldn't register for display changes: CGError \(registration.rawValue).")
        }
        let wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { _ in
            debouncer.signal("screens woke")
        }
        let executableSource = watchExecutable(at: environment.executablePath, agent: agent, log: log)

        withExtendedLifetime((appDelegate, debouncer, wakeObserver, executableSource)) {
            MainActor.assumeIsolated { NSApplication.shared.run() }
        }
        // `run()` returns only if something stopped the app; fail so launchd starts the watcher again.
        exit(EXIT_FAILURE)
    }

    /// The jobs in the order they run. Layout and mode jobs go before dithering, since a mode
    /// change may reset the framebuffer's properties.
    private static func jobs(log: @escaping (String) -> Void) -> [any WatcherJob] {
        [DitheringJob(environment: .live, log: log)]
    }

    /// Acts when the executable at `path` is deleted, renamed or revoked: when a new one appears
    /// there, reloads the agent so launchd starts the new build; else removes the plist so Login
    /// Items doesn't list a deleted app, and exits. Nil (logged) when the file can't be watched.
    private static func watchExecutable(at path: String, agent: WatcherAgent,
                                        log: @escaping (String) -> Void) -> DispatchSourceFileSystemObject? {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else {
            log("Couldn't watch \(path): \(String(cString: strerror(errno))).")
            return nil
        }
        // Off the main queue: waiting for a replacement blocks for up to 30 s, then the reload.
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: [.delete, .rename, .revoke],
                                                               queue: .global(qos: .utility))
        source.setEventHandler {
            switch waitForExecutable(at: path, exists: FileManager.default.isExecutableFile(atPath:),
                                     sleep: Thread.sleep(forTimeInterval:)) {
            case .replaced:
                Thread.sleep(forTimeInterval: replacementSettleDelay)
                if agent.reload() {
                    log("The executable was replaced; reloading the agent to start the new build.")
                    Thread.sleep(forTimeInterval: reloadTimeout)
                    log("The reload didn't stop the watcher; exiting so launchd restarts it.")
                } else {
                    log("The executable was replaced, but the agent reload didn't start; exiting so launchd restarts the watcher.")
                }
                exit(restartExitCode)
            case .removed:
                agent.removePlist()
                log("The executable is gone; removed the agent plist, exiting.")
                exit(0)
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }
}

/// Turns down Quit Apple events from scripts and tools that quit every app: accepting one would
/// exit 0, and launchd restarts the watcher only after a failure. Quits during logout, restart or
/// shutdown go through, recognized by the event's quit reason or by the power-off notification
/// that precedes them, so the watcher never holds up the end of a session.
@MainActor
final class QuitGuard: NSObject, NSApplicationDelegate {
    private let log: (String) -> Void
    private var sessionIsEnding = false
    private var powerOffObserver: NSObjectProtocol?

    init(log: @escaping (String) -> Void) {
        self.log = log
        super.init()
        powerOffObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessionIsEnding = true }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reason = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: kAEQuitReason)?.enumCodeValue
        if Self.allowsQuit(reason: reason, sessionIsEnding: sessionIsEnding) {
            return .terminateNow
        }
        log("Ignored a request to quit; the setting or Login Items turns the watcher off.")
        return .terminateCancel
    }

    nonisolated static func allowsQuit(reason: OSType?, sessionIsEnding: Bool) -> Bool {
        if sessionIsEnding { return true }
        guard let reason else { return false }
        return sessionEndingReasons.contains(reason)
    }

    private nonisolated static let sessionEndingReasons: Set<OSType> = [
        OSType(kAELogOut), OSType(kAEReallyLogOut), OSType(kAEShowRestartDialog), OSType(kAERestart),
        OSType(kAEShowShutdownDialog), OSType(kAEShutDown),
    ]
}
