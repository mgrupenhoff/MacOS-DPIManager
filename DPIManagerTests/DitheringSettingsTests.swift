import Foundation
import IOKit
import Testing
@testable import DPIManager

@MainActor
struct DitheringSettingsTests {
    private nonisolated static let bundleID = "com.example.DPIManager"
    private nonisolated static let label = "com.example.DPIManager.watcher"
    private nonisolated static let uid: uid_t = 501
    private nonisolated static let appsExecutable = "/Applications/DPIManager.app/Contents/MacOS/DPIManager"
    private nonisolated static let derivedDataExecutable =
        "/Users/x/Library/Developer/Xcode/DerivedData/DPIManager-abc/Build/Products/Debug/DPIManager.app/Contents/MacOS/DPIManager"

    @Test func applyOffSavesSetsAndInstalls() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        var states: [(id: UInt64, isExternal: Bool, enabled: Bool?)] = [
            (1, false, true),
            (2, true, true),
        ]
        var setCalls: [(UInt64, Bool)] = []
        var launchctlCalls: [[String]] = []
        var loaded = false

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: {
                states.map { Framebuffer(registryID: $0.id, isExternal: $0.isExternal, ditherEnabled: $0.enabled) }
            },
            setDither: { id, enabled in
                setCalls.append((id, enabled))
                if let index = states.firstIndex(where: { $0.id == id }) {
                    states[index].enabled = enabled
                }
                return KERN_SUCCESS
            },
            launchctl: { args in
                launchctlCalls.append(args)
                switch args.first {
                case "print":
                    let output = """
                    gui/501/\(Self.label) = {
                        pid = 4242
                    }
                    """
                    return loaded ? (0, output) : (113, "Could not find service")
                case "bootstrap":
                    loaded = true
                    return (0, "")
                default:
                    return (0, "")
                }
            }
        )

        let model = DitheringSettingsModel(environment: env)
        model.load()
        #expect(model.isSupported)
        #expect(model.saved == .system)
        #expect(!model.canApply)

        model.selection = .off
        #expect(model.canApply)
        model.apply()

        let savedConfig = try ProfileConfig.load(from: configURL)
        #expect(savedConfig.settings.dithering == .off)
        #expect(setCalls.count == 2)
        #expect(setCalls.allSatisfy { $0.1 == false })
        #expect(launchctlCalls.contains { $0.first == "bootstrap" })
        #expect(FileManager.default.fileExists(atPath: WatcherAgent(environment: env.agent).plistURL.path))
        #expect(model.saved == .off)
        #expect(model.message == nil)
        #expect(!model.canApply)
        #expect(!model.showsLoginItemsButton)
        #expect(model.statusLines.first == "Off on 2 displays.")
        #expect(model.statusLines.contains("Kept off in the background."))
    }

    @Test func applySystemRestoresAndRemoves() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        try ProfileConfig(displays: [], settings: AppSettings(dithering: .off)).save(to: configURL)

        var states: [(id: UInt64, isExternal: Bool, enabled: Bool?)] = [
            (1, false, false),
            (2, true, false),
        ]
        var setCalls: [(UInt64, Bool)] = []
        var launchctlCalls: [[String]] = []
        var loaded = true

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: {
                states.map { Framebuffer(registryID: $0.id, isExternal: $0.isExternal, ditherEnabled: $0.enabled) }
            },
            setDither: { id, enabled in
                setCalls.append((id, enabled))
                if let index = states.firstIndex(where: { $0.id == id }) {
                    states[index].enabled = enabled
                }
                return KERN_SUCCESS
            },
            launchctl: { args in
                launchctlCalls.append(args)
                switch args.first {
                case "print":
                    return loaded ? (0, "    pid = 4242") : (113, "Could not find service")
                case "bootout":
                    loaded = false
                    return (0, "")
                default:
                    return (0, "")
                }
            }
        )
        let agent = WatcherAgent(environment: env.agent)
        try writePlist(to: agent.plistURL, executablePath: Self.appsExecutable)

        let model = DitheringSettingsModel(environment: env)
        model.load()
        #expect(model.saved == .off)
        #expect(model.selection == .off)

        model.selection = .system
        model.apply()

        #expect(setCalls.count == 2)
        #expect(setCalls.allSatisfy { $0.1 == true })
        #expect(launchctlCalls.contains(["bootout", "gui/501/\(Self.label)"]))
        #expect(!FileManager.default.fileExists(atPath: agent.plistURL.path))
        #expect(model.saved == .system)
        #expect(model.message == nil)
        #expect(try ProfileConfig.load(from: configURL).settings.dithering == .system)
        #expect(model.statusLines == ["On."])
        #expect(!model.showsLoginItemsButton)
    }

    @Test func applyFailureReportsAndClaimsNothing() throws {
        let root = try TempRoot()
        let readOnlyDir = root.url.appendingPathComponent("readonly", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: readOnlyDir.path) }

        let configURL = readOnlyDir.appendingPathComponent("config.json")
        var setCalled = false
        var launchctlCalled = false

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: true)] },
            setDither: { _, _ in
                setCalled = true
                return KERN_SUCCESS
            },
            launchctl: { _ in
                launchctlCalled = true
                return (0, "")
            }
        )

        let model = DitheringSettingsModel(environment: env)
        model.load()
        model.selection = .off
        model.apply()

        #expect(model.message != nil)
        #expect(model.saved == .system)
        #expect(!setCalled)
        #expect(!launchctlCalled)
        #expect(!FileManager.default.fileExists(atPath: WatcherAgent(environment: env.agent).plistURL.path))
        #expect(model.statusLines == ["On."])
    }

    @Test func applyDitherFailureReportsAndDoesNotClaimSuccess() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        var states: [(id: UInt64, isExternal: Bool, enabled: Bool?)] = [
            (1, false, true),
            (2, true, true),
            (3, true, nil),
        ]
        var setCalls: [(UInt64, Bool)] = []

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: {
                states.map { Framebuffer(registryID: $0.id, isExternal: $0.isExternal, ditherEnabled: $0.enabled) }
            },
            setDither: { id, enabled in
                setCalls.append((id, enabled))
                if id == 1 { return KERN_FAILURE }
                if let index = states.firstIndex(where: { $0.id == id }) {
                    states[index].enabled = enabled
                }
                return KERN_SUCCESS
            },
            launchctl: { args in
                if args.first == "print" { return (113, "Could not find service") }
                return (0, "")
            }
        )

        let model = DitheringSettingsModel(environment: env)
        model.load()
        model.selection = .off
        model.apply()

        #expect(setCalls.count == 2)
        #expect(model.message != nil)
        #expect(model.message?.contains("built-in") == true)
        #expect(model.saved == .off)
        #expect(try ProfileConfig.load(from: configURL).settings.dithering == .off)
        #expect(model.statusLines == [
            "Off on 1 of 2 displays.",
            "The background agent isn't running; dithering returns after a restart.",
        ])
    }

    @Test func applyReconcileFailureReportsAndStillSaves() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        var enabled = true

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: enabled)] },
            setDither: { _, value in
                enabled = value
                return KERN_SUCCESS
            },
            launchctl: { args in
                switch args.first {
                case "print": return (113, "Could not find service")
                case "bootstrap": return (5, "Bootstrap failed: 5: Input/output error")
                default: return (0, "")
                }
            }
        )

        let model = DitheringSettingsModel(environment: env)
        model.load()
        model.selection = .off
        model.apply()

        #expect(model.message?.contains("Bootstrap failed") == true)
        #expect(model.saved == .off)
        #expect(try ProfileConfig.load(from: configURL).settings.dithering == .off)
        #expect(model.statusLines == [
            "Off on 1 display.",
            "The background agent isn't running; dithering returns after a restart.",
        ])
    }

    @Test func enforcementFailureStillSaves() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: true)] },
            setDither: { _, _ in KERN_FAILURE },
            launchctl: { args in
                if args.first == "print" { return (113, "Could not find service") }
                return (0, "")
            }
        )

        let model = DitheringSettingsModel(environment: env)
        model.load()
        model.selection = .off
        model.apply()

        #expect(model.saved == .off)
        #expect(model.message != nil)
        #expect(!model.canApply)
        #expect(try ProfileConfig.load(from: configURL).settings.dithering == .off)
    }

    @Test func disabledShowsLoginItemsHint() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        try ProfileConfig(displays: [], settings: AppSettings(dithering: .off)).save(to: configURL)

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: false)] },
            launchctl: { args in
                if args == ["print-disabled", "gui/501"] {
                    let output = """
                    disabled services = {
                        "\(Self.label)" => disabled
                    }
                    """
                    return (0, output)
                }
                return (113, "Could not find service")
            }
        )
        let agent = WatcherAgent(environment: env.agent)
        try writePlist(to: agent.plistURL, executablePath: Self.appsExecutable)

        let model = DitheringSettingsModel(environment: env)
        model.load()

        #expect(model.saved == .off)
        #expect(model.showsLoginItemsButton)
        #expect(model.statusLines == [
            "Off on 1 display.",
            "Allow DPIManager in Login Items to keep this after a restart.",
        ])
    }

    @Test func notRunningShowsBackgroundWarning() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        try ProfileConfig(displays: [], settings: AppSettings(dithering: .off)).save(to: configURL)

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: false)] },
            launchctl: { _ in (113, "Could not find service") }
        )

        let model = DitheringSettingsModel(environment: env)
        model.load()

        #expect(!model.showsLoginItemsButton)
        #expect(model.statusLines == [
            "Off on 1 display.",
            "The background agent isn't running; dithering returns after a restart.",
        ])
    }

    @Test func stillcolorLine() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")

        let runningEnv = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: false)] },
            isStillcolorRunning: { true }
        )
        let runningModel = DitheringSettingsModel(environment: runningEnv)
        runningModel.load()
        #expect(runningModel.statusLines.contains("Stillcolor is also running; quit one of them."))

        let quietEnv = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: true)] },
            isStillcolorRunning: { false }
        )
        let quietModel = DitheringSettingsModel(environment: quietEnv)
        quietModel.load()
        #expect(!quietModel.statusLines.contains("Stillcolor is also running; quit one of them."))
    }

    @Test func skippedOutsideApplications() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        var enabled = true
        var launchctlCalled = false

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            executablePath: Self.derivedDataExecutable,
            framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: enabled)] },
            setDither: { _, value in
                enabled = value
                return KERN_SUCCESS
            },
            launchctl: { _ in
                launchctlCalled = true
                return (0, "")
            }
        )

        let model = DitheringSettingsModel(environment: env)
        model.load()
        model.selection = .off
        model.apply()

        #expect(model.saved == .off)
        #expect(model.message == nil)
        #expect(!launchctlCalled)
        #expect(!FileManager.default.fileExists(atPath: WatcherAgent(environment: env.agent).plistURL.path))
        #expect(model.statusLines == [
            "Off on 1 display.",
            "The background agent runs only from an Applications folder.",
        ])
    }

    @Test func loadBadConfigReportsErrorAndDisablesApply() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        try Data("not json".utf8).write(to: configURL)

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: true)] }
        )

        let model = DitheringSettingsModel(environment: env)
        model.load()

        #expect(model.message?.hasPrefix("Couldn't read config.json: ") == true)
        #expect(!model.canApply)
        model.selection = .off
        #expect(!model.canApply)
    }

    @Test func unsupportedMacReportsNotSupported() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            framebuffers: { [] }
        )

        let model = DitheringSettingsModel(environment: env)
        #expect(!model.isSupported)
        model.load()
        #expect(!model.isSupported)
    }

    @Test func reconcileAtLaunchIgnoresBadConfig() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        try Data("{ invalid".utf8).write(to: configURL)
        var launchctlCalled = false

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            launchctl: { _ in
                launchctlCalled = true
                return (0, "")
            }
        )

        DitheringSettingsModel.reconcileAtLaunch(environment: env)

        #expect(!launchctlCalled)
        #expect(!FileManager.default.fileExists(atPath: WatcherAgent(environment: env.agent).plistURL.path))
    }

    @Test func reconcileAtLaunchInstallsEnabledJob() throws {
        let root = try TempRoot()
        let configURL = root.url.appendingPathComponent("config.json")
        try ProfileConfig(displays: [], settings: AppSettings(dithering: .off)).save(to: configURL)
        var launchctlCalls: [[String]] = []

        let env = makeEnvironment(
            configURL: configURL,
            home: root.url,
            launchctl: { args in
                launchctlCalls.append(args)
                if args.first == "print" { return (113, "Could not find service") }
                return (0, "")
            }
        )

        DitheringSettingsModel.reconcileAtLaunch(environment: env)

        #expect(launchctlCalls.contains { $0.first == "bootstrap" })
        #expect(FileManager.default.fileExists(atPath: WatcherAgent(environment: env.agent).plistURL.path))
    }

    // MARK: - Helpers

    private func makeEnvironment(
        configURL: URL,
        home: URL,
        executablePath: String = DitheringSettingsTests.appsExecutable,
        framebuffers: @escaping () -> [Framebuffer] = { [] },
        setDither: @escaping (UInt64, Bool) -> kern_return_t = { _, _ in KERN_SUCCESS },
        launchctl: @escaping ([String]) -> (status: Int32, output: String) = { _ in (0, "") },
        isStillcolorRunning: @escaping () -> Bool = { false }
    ) -> DitheringSettingsModel.Environment {
        DitheringSettingsModel.Environment(
            configURL: configURL,
            dithering: Dithering.Environment(framebuffers: framebuffers, setDither: setDither),
            agent: WatcherAgent.Environment(
                bundleID: Self.bundleID,
                executablePath: executablePath,
                homeDirectory: home,
                uid: Self.uid,
                launchctl: launchctl
            ),
            isStillcolorRunning: isStillcolorRunning
        )
    }

    private func writePlist(to url: URL, executablePath: String) throws {
        let data = try WatcherAgent.plistData(bundleID: Self.bundleID, executablePath: executablePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
}
