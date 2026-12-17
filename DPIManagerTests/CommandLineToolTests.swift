import Foundation
import IOKit
import Testing
@testable import DPIManager

struct CommandLineToolTests {
    private struct Capture: TextOutputStream {
        var text = ""
        mutating func write(_ string: String) { text += string }
    }

    private static let acerProfile = DisplayProfile(name: "Acer", vendorID: 0x472, productID: 0xEAA,
                                                    sizes: .init(extra: [PixelSize(width: 1600, height: 900)]))
    private static let dellProfile = DisplayProfile(name: "Dell", vendorID: 0x10AC, productID: 0xA132,
                                                    sizes: .init(extra: [PixelSize(width: 2560, height: 1080)]))

    private static func display(_ name: String, vendor: UInt32, product: UInt32, builtin: Bool = false) -> Display {
        Display(id: vendor, vendorID: vendor, productID: product, name: name,
                nativeSize: PixelSize(width: 1920, height: 1080), isBuiltin: builtin, isMain: builtin,
                currentMode: DisplayMode(pointSize: PixelSize(width: 1600, height: 900),
                                         pixelSize: PixelSize(width: 3200, height: 1800), refreshRate: 60),
                physicalWidthMM: 344)
    }

    private static let displays = [
        display("Built-in", vendor: 0x610, product: 0xA050, builtin: true),
        display("Acer PM161Q", vendor: 0x472, product: 0xEAA),
        display("New Monitor", vendor: 0x1234, product: 0x5678),
    ]

    /// A temporary overrides root with the Acer profile's file installed.
    private static func installedRoot() throws -> TempRoot {
        let root = try TempRoot()
        try root.install(acerProfile.fileContents(), for: acerProfile)
        return root
    }

    private static func environment(root: URL, displayResolutionEnabled: Bool? = true,
                                     runner: @escaping (InstallPlan) throws -> [String] = { _ in
                                         Issue.record("the runner shouldn't be called"); return []
                                     }) -> CommandLineTool.Environment {
        CommandLineTool.Environment(config: ProfileConfig(displays: [acerProfile, dellProfile]), root: root,
                                    displays: { displays }, displayResolutionEnabled: { displayResolutionEnabled },
                                    runner: runner)
    }

    private static func run(_ args: [String], environment: CommandLineTool.Environment) -> (status: Int32, output: String) {
        var output = Capture()
        let status = CommandLineTool.run(args, environment: environment, output: &output)
        return (status, output.text)
    }

    private static func run(_ args: [String], root: URL) -> (status: Int32, output: String) {
        run(args, environment: environment(root: root))
    }

    @Test func statusReportsProfilesAndDisplays() throws {
        let tempRoot = try Self.installedRoot()
        let root = tempRoot.url

        let (status, output) = Self.run(["status"], root: root)
        let lines = output.split(separator: "\n").map(String.init)
        #expect(status == 0)
        #expect(lines.contains("override Acer identical \(root.path)/DisplayVendorID-472/DisplayProductID-eaa"))
        #expect(lines.contains("override Dell missing \(root.path)/DisplayVendorID-10ac/DisplayProductID-a132"))
        #expect(lines.contains("DisplayResolutionEnabled: true"))
        #expect(lines.contains("connected Acer PM161Q 0x472:0xeaa has profile current 1600x900 HiDPI 60 Hz"))
        #expect(lines.contains("connected New Monitor 0x1234:0x5678 no profile current 1600x900 HiDPI 60 Hz"))
        #expect(!output.contains("Built-in"))
    }

    @Test func dryRunShowsChangesAndWritesNothing() throws {
        let tempRoot = try Self.installedRoot()
        let root = tempRoot.url
        let file = DisplayOverride.fileURL(vendorID: 0x472, productID: 0xEAA, root: root)
        try Data("<plist".utf8).write(to: file)
        let before = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()

        let (status, output) = Self.run(["install", "--dry-run"], root: root)
        #expect(status == 0)
        #expect(output.contains("override Acer unreadable"))
        #expect(output.contains("\n  The installed file doesn't parse ("))
        #expect(try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted() == before)
        #expect(try Data(contentsOf: file) == Data("<plist".utf8))
    }

    @Test func applyRefusesWithoutRoot() {
        #expect(Self.run(["apply", "/nonexistent"], root: FileManager.default.temporaryDirectory).status == 77)
    }

    @Test func installRunsPlanThroughRunner() throws {
        let root = try Self.installedRoot()
        var plans: [InstallPlan] = []
        let environment = Self.environment(root: root.url) { plan in
            plans.append(plan)
            return ["wrote somewhere"]
        }

        let (status, output) = Self.run(["install"], environment: environment)
        #expect(status == 0)
        #expect(plans == [InstallPlan(actions: [.write(vendorID: 0x10AC, productID: 0xA132, contents: try Self.dellProfile.fileContents())])])
        #expect(output.contains("override Dell missing"))
        #expect(output.hasSuffix("wrote somewhere\nUnplug and replug the monitors, or restart, to apply.\n"))
    }

    @Test func installWithNothingToDo() throws {
        let root = try Self.installedRoot()
        try root.install(Self.dellProfile.fileContents(), for: Self.dellProfile)
        let (status, output) = Self.run(["install"], environment: Self.environment(root: root.url))
        #expect(status == 0)
        #expect(output.hasSuffix("Nothing to install.\n"))
    }

    @Test func installSetsDisplayResolutionWhenUnset() throws {
        let root = try Self.installedRoot()
        try root.install(Self.dellProfile.fileContents(), for: Self.dellProfile)
        var plans: [InstallPlan] = []
        let environment = Self.environment(root: root.url, displayResolutionEnabled: nil) { plans.append($0); return [] }
        #expect(Self.run(["install"], environment: environment).status == 0)
        #expect(plans == [InstallPlan(enableDisplayResolution: true)])
    }

    @Test func installCanceled() throws {
        let root = try Self.installedRoot()
        let environment = Self.environment(root: root.url) { _ in throw PrivilegedRunnerError.canceled }
        #expect(Self.run(["install"], environment: environment).status == 1)
    }

    @Test func defaultProfileCoversUnprofiledExternalDisplays() throws {
        let (status, output) = Self.run(["default-profile"], root: FileManager.default.temporaryDirectory)
        #expect(status == 0)
        let config = try JSONDecoder().decode(ProfileConfig.self, from: Data(output.utf8))
        #expect(config.displays.map(\.name) == ["New Monitor"])
        #expect(config.displays.first?.vendorID == 0x1234)
        #expect(config.displays.first?.sizes?.aspectRatio?.evenOnly == true)
    }

    @Test(arguments: [
        ["--bogus"], ["status", "--bogus"], ["status", "--config"], ["status", "--dry-run"],
        ["modes", "--bogus"], ["modes", "--config", "/tmp/config.json"], ["nothing"], [],
        ["dithering", "--dry-run"], ["watch", "--bogus"], ["watch", "--config", "/tmp/config.json"],
    ])
    func badArgumentsAreUsageErrors(args: [String]) {
        let (status, _) = Self.run(args, root: FileManager.default.temporaryDirectory)
        #expect(status == 64)
    }

    @Test func modesCommandListsEachDisplay() {
        let builtinCurrent = DisplayMode(pointSize: PixelSize(width: 1512, height: 982),
                                         pixelSize: PixelSize(width: 3024, height: 1964),
                                         refreshRate: 120, isDefault: true)
        let builtinNative = DisplayMode(pointSize: PixelSize(width: 1512, height: 982),
                                        pixelSize: PixelSize(width: 1512, height: 982),
                                        refreshRate: 60)
        let builtin = Display(id: 1, vendorID: 0x610, productID: 0xA050, name: "Built-in",
                              nativeSize: PixelSize(width: 3024, height: 1964), isBuiltin: true, isMain: true,
                              currentMode: builtinCurrent, physicalWidthMM: 302,
                              modes: [builtinCurrent, builtinNative])

        let acerCurrent = DisplayMode(pointSize: PixelSize(width: 1600, height: 900),
                                      pixelSize: PixelSize(width: 3200, height: 1800),
                                      refreshRate: 60, isDefault: true)
        let acer1280x800 = DisplayMode(pointSize: PixelSize(width: 1280, height: 800),
                                       pixelSize: PixelSize(width: 2560, height: 1600),
                                       refreshRate: 60)
        let acer1280x720HiDPI = DisplayMode(pointSize: PixelSize(width: 1280, height: 720),
                                            pixelSize: PixelSize(width: 2560, height: 1440),
                                            refreshRate: 60)
        let acer1280x720OneX = DisplayMode(pointSize: PixelSize(width: 1280, height: 720),
                                           pixelSize: PixelSize(width: 1280, height: 720),
                                           refreshRate: 60)
        let acerNative = DisplayMode(pointSize: PixelSize(width: 1920, height: 1080),
                                     pixelSize: PixelSize(width: 1920, height: 1080),
                                     refreshRate: 60, isNative: true)
        let acer = Display(id: 2, vendorID: 0x472, productID: 0xEAA, name: "Acer PM161Q",
                           nativeSize: PixelSize(width: 1920, height: 1080), isBuiltin: false, isMain: false,
                           currentMode: acerCurrent, physicalWidthMM: 344,
                           modes: [acerNative, acerCurrent, acer1280x800, acer1280x720HiDPI, acer1280x720OneX])
        var acerWithLimit = acer
        acerWithLimit.maxBackingSize = PixelSize(width: 6144, height: 4608)

        let env = CommandLineTool.Environment(
            config: nil,
            defaultConfigURL: URL(fileURLWithPath: "/nonexistent/config.json"),
            displays: { [builtin, acerWithLimit] }
        )
        let (status, output) = Self.run(["modes"], environment: env)
        #expect(status == 0)
        #expect(output.split(separator: "\n").map(String.init) == [
            "Built-in 0x610:0xa050",
            "  1512×982 · 1512×982 px · 60 Hz",
            "  1512×982 · 3024×1964 px · 120 Hz · HiDPI · default · in use",
            "Acer PM161Q 0x472:0xeaa",
            "  Largest backing store: 6144×4608 px",
            "  1280×720 · 1280×720 px · 60 Hz",
            "  1280×720 · 2560×1440 px · 60 Hz · HiDPI",
            "  1280×800 · 2560×1600 px · 60 Hz · HiDPI",
            "  1600×900 · 3200×1800 px · 60 Hz · HiDPI · default · in use",
            "  1920×1080 · 1920×1080 px · 60 Hz · native",
        ])
    }

    @Test func ditheringCommandPrintsStatus() throws {
        let home = try TempRoot()
        let agentEnvironment = WatcherAgent.Environment(
            bundleID: "com.example.DPIManager", executablePath: "/Applications/DPIManager.app/Contents/MacOS/DPIManager",
            homeDirectory: home.url, uid: 501,
            launchctl: { args in args.first == "print" ? (0, "\tstate = running\n\tpid = 42\n") : (0, "") }
        )
        let agent = WatcherAgent(environment: agentEnvironment)
        try FileManager.default.createDirectory(at: agent.plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try WatcherAgent.plistData(bundleID: agentEnvironment.bundleID, executablePath: agentEnvironment.executablePath).write(to: agent.plistURL)
        let env = CommandLineTool.Environment(
            config: ProfileConfig(displays: [], settings: AppSettings(dithering: .off)),
            dithering: Dithering.Environment(
                framebuffers: { [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: false),
                                 Framebuffer(registryID: 2, isExternal: true, ditherEnabled: false)] },
                setDither: { _, _ in Issue.record("dithering is read-only"); return KERN_FAILURE }
            ),
            agent: agentEnvironment
        )

        let (status, output) = Self.run(["dithering"], environment: env)
        #expect(status == 0)
        #expect(output == """
            setting: off
            built-in: off
            external: off
            agent: running (pid 42)

            """)
    }

    @Test func usageListsDithering() {
        #expect(CommandLineTool.usage.contains("DPIManager dithering"))
        #expect(!CommandLineTool.usage.contains("watch"))
    }

    @Test func installUsesEvenOnlyFilterFromConfig() throws {
        let root = try TempRoot()
        let profile = DisplayProfile(
            name: "Acer", vendorID: 0x472, productID: 0xEAA,
            nativeSize: PixelSize(width: 1920, height: 1080),
            sizes: .init(aspectRatio: .init(minWidth: 1280, maxWidth: 1920, step: 2, evenOnly: true))
        )
        var plans: [InstallPlan] = []
        let env = CommandLineTool.Environment(
            config: ProfileConfig(displays: [profile]),
            root: root.url,
            displays: { Self.displays },
            displayResolutionEnabled: { true },
            runner: { plans.append($0); return [] }
        )

        let (status, _) = Self.run(["install"], environment: env)
        #expect(status == 0)
        #expect(plans == [InstallPlan(actions: [.write(vendorID: 0x472, productID: 0xEAA, contents: try profile.fileContents())])])
        let plist = try OverrideStatus.parse(try profile.fileContents())
        let entries = try #require(plist["scale-resolutions"] as? [Data])
        #expect(entries.count == 5)
    }
}
