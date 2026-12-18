import Foundation

/// A text output stream that writes to a file handle such as stdout or stderr.
struct FileHandleStream: TextOutputStream {
    private let handle: FileHandle

    init(_ handle: FileHandle) { self.handle = handle }

    func write(_ string: String) { handle.write(Data(string.utf8)) }
}

/// The command line of the app binary:
///
///     DPIManager status [--config <path>]
///     DPIManager install [--dry-run] [--config <path>]
///     DPIManager default-profile [--config <path>]
///     DPIManager dithering [--config <path>]
///     DPIManager modes
enum CommandLineTool {
    /// `apply` and `watch` are internal: `PrivilegedRunner` runs `apply` as root and the LaunchAgent
    /// runs `watch`, so they aren't in the usage text.
    static let commands: Set<String> = ["status", "install", "default-profile", "dithering", "modes", "apply", "watch"]

    /// Everything the commands read from or change on this Mac. Tests replace parts of it.
    struct Environment {
        /// Nil: load the file given with `--config`, else `defaultConfigURL`.
        var config: ProfileConfig?
        var defaultConfigURL = ProfileConfig.defaultURL
        var root = DisplayOverride.overridesRoot
        var displays: () -> [Display] = { MainActor.assumeIsolated { DisplayManager.connectedDisplays() } }
        var displayResolutionEnabled: () -> Bool? = { WindowServerPreferences.displayResolutionEnabled() }
        var runner: (InstallPlan) throws -> [String] = PrivilegedRunner.run
        var dithering: Dithering.Environment = .live
        var agent: WatcherAgent.Environment = .live
    }

    static let usage = """
        usage: DPIManager status [--config <path>]
               DPIManager install [--dry-run] [--config <path>]
               DPIManager default-profile [--config <path>]
               DPIManager dithering [--config <path>]
               DPIManager modes
        """

    private static let usageError: Int32 = 64
    private static let notRoot: Int32 = 77

    /// Runs `args` (the command and its options). Results go to `output`; errors and usage go to stderr.
    static func run(_ args: [String], environment: Environment = Environment(),
                    output: inout some TextOutputStream) -> Int32 {
        var errors = FileHandleStream(.standardError)
        if args.first == "apply" {
            return apply(Array(args.dropFirst()), output: &output, errors: &errors)
        }
        if args.first == "watch" {
            guard args.count == 1 else {
                print(usage, to: &errors)
                return usageError
            }
            Watcher.run()
        }
        if args.first == "modes" {
            guard args.count == 1 else {
                print(usage, to: &errors)
                return usageError
            }
            printModes(displays: environment.displays(), to: &output)
            return 0
        }
        guard let command = args.first, commands.contains(command),
              let options = Options(Array(args.dropFirst()), allowing: command == "install" ? ["--dry-run"] : []) else {
            print(usage, to: &errors)
            return usageError
        }

        do {
            let config = try environment.config ?? ProfileConfig.load(from: options.configURL ?? environment.defaultConfigURL)
            switch command {
            case "default-profile":
                try printDefaultProfile(config: config, displays: environment.displays(), to: &output)
            case "install":
                try printStatus(config: config, environment: environment, showChanges: true, to: &output)
                if !options.dryRun {
                    try install(config: config, environment: environment, to: &output)
                }
            case "dithering":
                printDithering(config: config, environment: environment, to: &output)
            default:
                try printStatus(config: config, environment: environment, showChanges: false, to: &output)
            }
            return 0
        } catch PrivilegedRunnerError.canceled {
            print("Canceled.", to: &errors)
            return 1
        } catch {
            print("error: \(error.localizedDescription)", to: &errors)
            return 1
        }
    }

    private static func install(config: ProfileConfig, environment: Environment,
                                to output: inout some TextOutputStream) throws {
        let plan = try InstallPlan.install(config.displays, root: environment.root,
                                           displayResolutionEnabled: environment.displayResolutionEnabled())
        guard !plan.isEmpty else {
            print("Nothing to install.", to: &output)
            return
        }
        try environment.runner(plan).forEach { print($0, to: &output) }
        print("Unplug and replug the monitors, or restart, to apply.", to: &output)
    }

    /// `apply <plan.json>`: carries out a plan written by `PrivilegedRunner`. Root only.
    private static func apply(_ args: [String], output: inout some TextOutputStream,
                              errors: inout FileHandleStream) -> Int32 {
        guard args.count == 1 else {
            print(usage, to: &errors)
            return usageError
        }
        guard geteuid() == 0 else {
            print("apply must run as root", to: &errors)
            return notRoot
        }
        do {
            let plan = try JSONDecoder().decode(InstallPlan.self, from: Data(contentsOf: URL(fileURLWithPath: args[0])))
            try PlanExecutor().execute(plan).forEach { print($0, to: &output) }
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

    private static func printStatus(config: ProfileConfig, environment: Environment, showChanges: Bool,
                                    to output: inout some TextOutputStream) throws {
        for profile in config.displays {
            let status = try OverrideStatus.check(profile, root: environment.root)
            print("override \(profile.label) \(status.state.rawValue) \(status.fileURL.path)", to: &output)
            if showChanges {
                status.changes.forEach { print("  \($0)", to: &output) }
            }
        }
        print("DisplayResolutionEnabled: \(environment.displayResolutionEnabled().map(String.init) ?? "unset")", to: &output)
        for display in environment.displays() where !display.isBuiltin {
            let hasProfile = config.profile(vendorID: display.vendorID, productID: display.productID) != nil
            print("connected \(display.name) \(display.modelIDDescription)"
                  + " \(hasProfile ? "has profile" : "no profile") current \(display.currentMode?.description ?? "unknown")",
                  to: &output)
        }
    }

    /// The dithering setting, `enableDither` on each framebuffer and the watcher agent's state.
    private static func printDithering(config: ProfileConfig, environment: Environment,
                                       to output: inout some TextOutputStream) {
        print("setting: \(config.settings.dithering.rawValue)", to: &output)
        for framebuffer in environment.dithering.framebuffers() {
            print("\(framebuffer.kind): \(framebuffer.ditherEnabled.map { $0 ? "on" : "off" } ?? "n/a")", to: &output)
        }
        print("agent: \(agentDescription(WatcherAgent(environment: environment.agent).state()))", to: &output)
    }

    private static func agentDescription(_ state: WatcherAgent.State) -> String {
        switch state {
        case .notInstalled: "not installed"
        case .disabled: "disabled in Login Items"
        case .notRunning: "not running"
        case .running(let pid): "running (pid \(pid))"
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

    /// Every connected display with every public CoreGraphics mode macOS offers it.
    private static func printModes(displays: [Display], to output: inout some TextOutputStream) {
        for display in displays {
            print("\(display.name) \(display.modelIDDescription)", to: &output)
            if let limit = display.maxBackingSize {
                print("  Largest backing store: \(limit.displayText) px", to: &output)
            }
            for mode in display.sortedModes {
                print("  \(mode.listLine(current: display.currentMode))", to: &output)
            }
        }
    }
}
