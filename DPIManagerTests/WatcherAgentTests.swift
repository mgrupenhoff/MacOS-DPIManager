import Foundation
import ServiceManagement
import Testing
@testable import DPIManager

struct WatcherAgentTests {
    private static let bundleID = "com.example.DPIManager"
    private static let label = "com.example.DPIManager.watcher"
    private static let uid: uid_t = 501
    private static let appsExecutable = "/Applications/DPIManager.app/Contents/MacOS/DPIManager"

    @Test func plistHasExactKeys() throws {
        let data = try WatcherAgent.plistData(bundleID: Self.bundleID, executablePath: Self.appsExecutable)
        var format: PropertyListSerialization.PropertyListFormat = .binary
        let decoded = try #require(
            PropertyListSerialization.propertyList(from: data, format: &format) as? NSDictionary
        )

        #expect(format == .xml)
        let expected: NSDictionary = [
            "Label": Self.label,
            "AssociatedBundleIdentifiers": [Self.bundleID],
            "ProgramArguments": [Self.appsExecutable, "watch"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
        #expect(decoded == expected)
    }

    @Test func labelAndPlistURLUseBundleIDAndHome() throws {
        let home = try TempRoot()
        let agent = makeAgent(home: home.url)

        #expect(agent.label == Self.label)
        #expect(agent.plistURL == home.url.appendingPathComponent("Library/LaunchAgents/\(Self.label).plist"))
    }

    @Test func canInstallChecksApplicationsFolders() throws {
        let home = try TempRoot()
        let userApps = home.url.appendingPathComponent("Applications/DPIManager.app/Contents/MacOS/DPIManager").path
        let derivedData = "/Users/x/Library/Developer/Xcode/DerivedData/DPIManager-abc/Build/Products/Debug/DPIManager.app/Contents/MacOS/DPIManager"

        #expect(makeAgent(home: home.url, executablePath: Self.appsExecutable).canInstall)
        #expect(makeAgent(home: home.url, executablePath: userApps).canInstall)
        #expect(!makeAgent(home: home.url, executablePath: derivedData).canInstall)
        #expect(!makeAgent(home: home.url, executablePath: "/ApplicationsExtra/DPIManager").canInstall)
        #expect(!makeAgent(home: home.url, executablePath: home.url.appendingPathComponent("ApplicationsExtra/DPIManager").path).canInstall)
        #expect(!makeAgent(home: home.url, executablePath: "").canInstall)
    }

    @Test func installsWhenEnabled() throws {
        let home = try TempRoot()
        var calls: [[String]] = []
        let agent = makeAgent(home: home.url) { args in
            calls.append(args)
            switch args.first {
            case "print": return (113, "Could not find service")
            default: return (0, "")
            }
        }

        let result = try agent.reconcile(enabled: true)

        #expect(result == .installed)
        let written = try Data(contentsOf: agent.plistURL)
        #expect(written == (try WatcherAgent.plistData(bundleID: Self.bundleID, executablePath: Self.appsExecutable)))

        let printCall = ["print", "gui/501/\(Self.label)"]
        let bootstrapCall = ["bootstrap", "gui/501", agent.plistURL.path]
        let printIndex = try #require(calls.firstIndex(of: printCall))
        let bootstrapIndex = try #require(calls.firstIndex(of: bootstrapCall))
        #expect(printIndex < bootstrapIndex)
        #expect(!calls.contains { $0.first == "bootout" })
    }

    @Test func rewritesWhenAppMoved() throws {
        let home = try TempRoot()
        let oldExecutable = home.url.appendingPathComponent("Applications/DPIManager.app/Contents/MacOS/DPIManager").path
        var calls: [[String]] = []
        let agent = makeAgent(home: home.url, executablePath: Self.appsExecutable) { args in
            calls.append(args)
            return (0, "")
        }
        try writePlist(to: agent.plistURL, executablePath: oldExecutable)

        let result = try agent.reconcile(enabled: true)

        #expect(result == .installed)
        let written = try Data(contentsOf: agent.plistURL)
        #expect(written == (try WatcherAgent.plistData(bundleID: Self.bundleID, executablePath: Self.appsExecutable)))

        let bootoutIndex = try #require(calls.firstIndex(of: ["bootout", "gui/501/\(Self.label)"]))
        let bootstrapIndex = try #require(calls.firstIndex(of: ["bootstrap", "gui/501", agent.plistURL.path]))
        #expect(bootoutIndex < bootstrapIndex)
    }

    @Test func unchangedWhenCurrent() throws {
        let home = try TempRoot()
        var calls: [[String]] = []
        let agent = makeAgent(home: home.url) { args in
            calls.append(args)
            return (0, "")
        }
        try writePlist(to: agent.plistURL, executablePath: Self.appsExecutable)

        let result = try agent.reconcile(enabled: true)

        #expect(result == .unchanged)
        #expect(!calls.contains { $0.first == "bootout" || $0.first == "bootstrap" })
    }

    @Test func reloadsWhenPlistCurrentButNotLoaded() throws {
        let home = try TempRoot()
        var calls: [[String]] = []
        let agent = makeAgent(home: home.url) { args in
            calls.append(args)
            if args.first == "print" { return (113, "Could not find service") }
            return (0, "")
        }
        try writePlist(to: agent.plistURL, executablePath: Self.appsExecutable)

        let result = try agent.reconcile(enabled: true)

        #expect(result == .installed)
        #expect(!calls.contains { $0.first == "bootout" })
        #expect(calls.contains(["bootstrap", "gui/501", agent.plistURL.path]))
    }

    @Test func skipsOutsideApplications() throws {
        let home = try TempRoot()
        let derivedData = "/Users/x/Library/Developer/Xcode/DerivedData/DPIManager-abc/Build/Products/Debug/DPIManager.app/Contents/MacOS/DPIManager"
        var calls: [[String]] = []
        let agent = makeAgent(home: home.url, executablePath: derivedData) { args in
            calls.append(args)
            return (0, "")
        }
        let original = try writePlist(to: agent.plistURL, executablePath: Self.appsExecutable)

        let result = try agent.reconcile(enabled: true)

        #expect(result == .skipped("The background agent runs only from an Applications folder."))
        #expect(try Data(contentsOf: agent.plistURL) == original)
        #expect(calls.isEmpty)
    }

    @Test func respectsDisabled() throws {
        let home = try TempRoot()
        var calls: [[String]] = []
        let agent = makeAgent(home: home.url) { args in
            calls.append(args)
            if args == ["print-disabled", "gui/501"] {
                return (0, "disabled services = {\n\t\"\(Self.label)\" => disabled\n}\n")
            }
            return (113, "Could not find service")
        }
        let original = try writePlist(to: agent.plistURL, executablePath: "/Applications/Old.app/Contents/MacOS/DPIManager")

        let result = try agent.reconcile(enabled: true)

        #expect(result == .unchanged)
        #expect(try Data(contentsOf: agent.plistURL) == original)
        #expect(!calls.contains { $0.first == "bootout" || $0.first == "bootstrap" })
    }

    @Test func removesWhenDisabledConfig() throws {
        let home = try TempRoot()
        var calls: [[String]] = []
        let agent = makeAgent(home: home.url) { args in
            calls.append(args)
            return (0, "")
        }
        try writePlist(to: agent.plistURL, executablePath: Self.appsExecutable)

        let removed = try agent.reconcile(enabled: false)

        #expect(removed == .removed)
        #expect(!FileManager.default.fileExists(atPath: agent.plistURL.path))
        #expect(calls.contains(["bootout", "gui/501/\(Self.label)"]))

        // Second call when nothing is loaded and no plist exists.
        var secondCalls: [[String]] = []
        let emptyAgent = makeAgent(home: home.url) { args in
            secondCalls.append(args)
            return (113, "Could not find service")
        }

        let unchanged = try emptyAgent.reconcile(enabled: false)

        #expect(unchanged == .unchanged)
        #expect(!secondCalls.contains { $0.first == "bootout" })
    }

    @Test func removesOutsideApplicationsWhenDisabledConfig() throws {
        let home = try TempRoot()
        let derivedData = "/Users/x/Library/Developer/Xcode/DerivedData/DPIManager/DPIManager"
        var calls: [[String]] = []
        let agent = makeAgent(home: home.url, executablePath: derivedData) { args in
            calls.append(args)
            return (0, "")
        }
        try writePlist(to: agent.plistURL, executablePath: Self.appsExecutable)

        let result = try agent.reconcile(enabled: false)

        #expect(result == .removed)
        #expect(!FileManager.default.fileExists(atPath: agent.plistURL.path))
        #expect(calls.contains(["bootout", "gui/501/\(Self.label)"]))
    }

    @Test func stateParsing() throws {
        let home = try TempRoot()

        // No plist file -> notInstalled without needing launchctl.
        let missing = makeAgent(home: home.url) { _ in (0, "\tpid = 60240\n") }
        #expect(missing.state() == .notInstalled)

        try writePlist(to: missing.plistURL, executablePath: Self.appsExecutable)

        // Running with pid.
        let running = makeAgent(home: home.url) { args in
            if args == ["print-disabled", "gui/501"] {
                return (0, "disabled services = {\n\t\"\(Self.label)\" => enabled\n}\n")
            }
            return (0, "gui/501/\(Self.label) = {\n\tstate = running\n\tpid = 60240\n}\n")
        }
        #expect(running.state() == .running(pid: 60240))

        // Exit 0 without pid -> notRunning.
        let idle = makeAgent(home: home.url) { args in
            if args == ["print-disabled", "gui/501"] { return (0, "") }
            return (0, "gui/501/\(Self.label) = {\n\tstate = not running\n}\n")
        }
        #expect(idle.state() == .notRunning)

        // Nonzero print -> notRunning.
        let unloaded = makeAgent(home: home.url) { args in
            if args == ["print-disabled", "gui/501"] { return (0, "") }
            return (113, "Could not find service")
        }
        #expect(unloaded.state() == .notRunning)

        // Disabled via "=> disabled".
        let disabledWord = makeAgent(home: home.url) { args in
            if args == ["print-disabled", "gui/501"] {
                return (0, "disabled services = {\n\t\"\(Self.label)\" => disabled\n}\n")
            }
            return (0, "\tpid = 60240\n")
        }
        #expect(disabledWord.state() == .disabled)

        // Disabled via "=> true".
        let disabledBool = makeAgent(home: home.url) { args in
            if args == ["print-disabled", "gui/501"] {
                return (0, "disabled services = {\n\t\"\(Self.label)\" => true\n}\n")
            }
            return (0, "\tpid = 60240\n")
        }
        #expect(disabledBool.state() == .disabled)

        // Off in Login Items, which launchd still reports as enabled.
        let offInLoginItems = makeAgent(home: home.url, loginItemStatus: { url in
            url == missing.plistURL ? .requiresApproval : .enabled
        }) { args in
            if args == ["print-disabled", "gui/501"] {
                return (0, "disabled services = {\n\t\"\(Self.label)\" => enabled\n}\n")
            }
            return (113, "Could not find service")
        }
        #expect(offInLoginItems.state() == .disabled)
    }

    @Test func respectsOffInLoginItems() throws {
        let home = try TempRoot()
        var calls: [[String]] = []
        let agent = makeAgent(home: home.url, loginItemStatus: { _ in .requiresApproval }) { args in
            calls.append(args)
            return (113, "Could not find service")
        }
        let original = try writePlist(to: agent.plistURL, executablePath: "/Applications/Old.app/Contents/MacOS/DPIManager")

        let result = try agent.reconcile(enabled: true)

        #expect(result == .unchanged)
        #expect(try Data(contentsOf: agent.plistURL) == original)
        #expect(!calls.contains { $0.first == "bootout" || $0.first == "bootstrap" })
    }

    @Test func bootstrapFailureThrows() throws {
        let home = try TempRoot()
        let message = "Bootstrap failed: 5: Input/output error"
        let agent = makeAgent(home: home.url) { args in
            switch args.first {
            case "print": return (113, "Could not find service")
            case "bootstrap": return (5, "\(message)\n")
            default: return (0, "")
            }
        }

        do {
            _ = try agent.reconcile(enabled: true)
            Issue.record("Expected reconcile to throw when bootstrap fails")
        } catch {
            #expect(error.localizedDescription.contains(message))
        }
    }

    @Test func removePlistDeletesOnlyFile() throws {
        let home = try TempRoot()
        var calls: [[String]] = []
        let agent = makeAgent(home: home.url) { args in
            calls.append(args)
            return (0, "")
        }
        try writePlist(to: agent.plistURL, executablePath: Self.appsExecutable)

        agent.removePlist()

        #expect(!FileManager.default.fileExists(atPath: agent.plistURL.path))
        #expect(calls.isEmpty)

        // Calling again when already gone is a safe no-op.
        agent.removePlist()
        #expect(calls.isEmpty)
    }

    @Test func removeKeepsPlistWhenBootoutFails() throws {
        let home = try TempRoot()
        let message = "Boot-out failed: 5: Input/output error"
        let agent = makeAgent(home: home.url) { args in
            switch args.first {
            case "print": return (0, "")
            case "bootout": return (5, "\(message)\n")
            default: return (0, "")
            }
        }
        try writePlist(to: agent.plistURL, executablePath: Self.appsExecutable)

        do {
            _ = try agent.reconcile(enabled: false)
            Issue.record("Expected reconcile(enabled: false) to throw when bootout fails")
        } catch let error as WatcherAgentError {
            #expect(error == .launchctlFailed(subcommand: "bootout", status: 5, output: "\(message)\n"))
            #expect(error.localizedDescription.contains(message))
        }
        #expect(FileManager.default.fileExists(atPath: agent.plistURL.path))
    }

    @Test func removeToleratesNotLoaded() throws {
        let home = try TempRoot()
        for status: Int32 in [3, 113] {
            let agent = makeAgent(home: home.url) { args in
                switch args.first {
                case "print": return (0, "")
                case "bootout": return (status, "Boot-out failed: \(status): No such process\n")
                default: return (0, "")
                }
            }
            try writePlist(to: agent.plistURL, executablePath: Self.appsExecutable)

            let result = try agent.reconcile(enabled: false)

            #expect(result == .removed)
            #expect(!FileManager.default.fileExists(atPath: agent.plistURL.path))
        }
    }

    @Test func waitsForUnloadBeforeBootstrap() throws {
        let home = try TempRoot()
        let oldExecutable = home.url.appendingPathComponent("Applications/DPIManager.app/Contents/MacOS/DPIManager").path
        var calls: [[String]] = []
        var sleeps: [TimeInterval] = []
        var bootedOut = false
        var printsAfterBootout = 0

        let agent = makeAgent(
            home: home.url,
            executablePath: Self.appsExecutable,
            sleep: { sleeps.append($0) }
        ) { args in
            calls.append(args)
            switch args.first {
            case "print":
                guard bootedOut else { return (0, "") }
                printsAfterBootout += 1
                return printsAfterBootout <= 2 ? (0, "") : (113, "Could not find service")
            case "bootout":
                bootedOut = true
                return (0, "")
            default:
                return (0, "")
            }
        }
        try writePlist(to: agent.plistURL, executablePath: oldExecutable)

        let result = try agent.reconcile(enabled: true)

        #expect(result == .installed)
        #expect(printsAfterBootout == 3)
        #expect(sleeps == [0.1, 0.1])

        let bootoutIndex = try #require(calls.firstIndex(of: ["bootout", "gui/501/\(Self.label)"]))
        let bootstrapIndex = try #require(calls.firstIndex(of: ["bootstrap", "gui/501", agent.plistURL.path]))
        let postBootoutPrintIndices = calls.indices.filter { index in
            index > bootoutIndex && calls[index] == ["print", "gui/501/\(Self.label)"]
        }
        #expect(postBootoutPrintIndices.count == 3)
        let thirdPrintIndex = try #require(postBootoutPrintIndices.dropFirst(2).first)
        #expect(bootstrapIndex > thirdPrintIndex)
    }

    @Test func reloadSpawnsBootoutThenBootstrap() throws {
        let home = try TempRoot()
        for started in [true, false] {
            var spawned: [[String]] = []
            var launchctlCalls = 0
            let agent = WatcherAgent(environment: WatcherAgent.Environment(
                bundleID: Self.bundleID,
                executablePath: Self.appsExecutable,
                homeDirectory: home.url,
                uid: Self.uid,
                launchctl: { _ in
                    launchctlCalls += 1
                    return (0, "")
                },
                spawnDetached: { spawned.append($0); return started }
            ))

            #expect(agent.reload() == started)

            #expect(launchctlCalls == 0)
            let command = try #require(spawned.first)
            #expect(spawned.count == 1)
            #expect(Array(command.prefix(2)) == ["/bin/sh", "-c"])
            #expect(Array(command.dropFirst(3)) == ["sh", "gui/501/\(Self.label)", "gui/501", agent.plistURL.path])
            let script = command[2]
            let bootout = try #require(script.range(of: #"/bin/launchctl bootout "$1""#))
            let bootstrap = try #require(script.range(of: #"/bin/launchctl bootstrap "$2" "$3""#))
            #expect(bootout.upperBound <= bootstrap.lowerBound)
        }
    }

    // MARK: - Helpers

    private func makeAgent(
        home: URL,
        executablePath: String = WatcherAgentTests.appsExecutable,
        loginItemStatus: @escaping (URL) -> SMAppService.Status = { _ in .enabled },
        sleep: @escaping (TimeInterval) -> Void = { _ in },
        launchctl: @escaping ([String]) -> (status: Int32, output: String) = { _ in (0, "") }
    ) -> WatcherAgent {
        WatcherAgent(environment: WatcherAgent.Environment(
            bundleID: Self.bundleID,
            executablePath: executablePath,
            homeDirectory: home,
            uid: Self.uid,
            launchctl: launchctl,
            loginItemStatus: loginItemStatus,
            sleep: sleep
        ))
    }

    @discardableResult
    private func writePlist(to url: URL, executablePath: String) throws -> Data {
        let data = try WatcherAgent.plistData(bundleID: Self.bundleID, executablePath: executablePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return data
    }
}
