import Foundation
import Testing
@testable import DPIManager

struct PlanExecutorTests {
    private static let acer = DisplayModelID(vendorID: 0x472, productID: 0xEAA)
    private static let dell = DisplayModelID(vendorID: 0x10AC, productID: 0xA132)
    private static let otherDell = DisplayModelID(vendorID: 0x10AC, productID: 0xA133)
    private static let stamp = "20261214-093000"

    /// Temp overrides root, backups root and preferences file, with a fixed clock.
    private final class Setup {
        let overrides: TempRoot
        let scratch: TempRoot
        let executor: PlanExecutor

        init() throws {
            overrides = try TempRoot()
            scratch = try TempRoot()
            var components = DateComponents(year: 2026, month: 12, day: 14, hour: 9, minute: 30)
            components.calendar = Calendar.current
            let date = try #require(components.date)
            executor = PlanExecutor(root: overrides.url,
                                    backupsRoot: scratch.url.appendingPathComponent("Backups"),
                                    windowServerPreferencesPath: scratch.url.appendingPathComponent("com.apple.windowserver").path,
                                    now: { date })
        }

        var backups: URL { executor.backupsRoot }
        func file(_ target: DisplayModelID) -> URL {
            DisplayOverride.fileURL(vendorID: target.vendorID, productID: target.productID, root: overrides.url)
        }
    }

    private static func contents(_ target: DisplayModelID, width: UInt32 = 1600) throws -> Data {
        try DisplayOverride(vendorID: target.vendorID, productID: target.productID,
                            sizes: [PixelSize(width: width, height: 900)]).xmlData()
    }

    private static func write(_ target: DisplayModelID, _ contents: Data) -> InstallPlan.Action {
        .write(vendorID: target.vendorID, productID: target.productID, contents: contents)
    }

    @Test func writesNewFileWithoutBackup() throws {
        let setup = try Setup()
        let contents = try Self.contents(Self.acer)
        let log = try setup.executor.execute(InstallPlan(actions: [Self.write(Self.acer, contents)]))

        let file = setup.file(Self.acer)
        #expect(try Data(contentsOf: file) == contents)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o644)
        #expect(!FileManager.default.fileExists(atPath: setup.backups.path))
        #expect(log == ["wrote \(file.path)"])
    }

    @Test func overwriteBacksUpOldFile() throws {
        let setup = try Setup()
        let old = try Self.contents(Self.acer, width: 1280)
        try setup.overrides.install(old, for: Self.acer)

        let log = try setup.executor.execute(InstallPlan(actions: [Self.write(Self.acer, Self.contents(Self.acer))]))

        let backup = setup.backups.appendingPathComponent("\(Self.stamp)/DisplayVendorID-472/DisplayProductID-eaa")
        #expect(try Data(contentsOf: backup) == old)
        #expect(try Data(contentsOf: setup.file(Self.acer)) == Self.contents(Self.acer))
        #expect(log.first == "backed up \(setup.file(Self.acer).path) to \(backup.path)")
    }

    @Test func invalidPlanChangesNothing() throws {
        let otherIDs = try Self.contents(Self.dell)
        for bad in [Data("junk".utf8), otherIDs] {
            let setup = try Setup()
            let old = try Self.contents(Self.acer, width: 1280)
            try setup.overrides.install(old, for: Self.acer)
            let plan = try InstallPlan(actions: [Self.write(Self.dell, Self.contents(Self.dell)), Self.write(Self.acer, bad)],
                                   enableDisplayResolution: true)

            #expect(throws: PlanError.self) { try setup.executor.execute(plan) }
            #expect(setup.overrides.files == ["DisplayVendorID-472", "DisplayVendorID-472/DisplayProductID-eaa"])
            #expect(try Data(contentsOf: setup.file(Self.acer)) == old)
            #expect(!FileManager.default.fileExists(atPath: setup.backups.path))
            #expect(WindowServerPreferences.displayResolutionEnabled(path: setup.executor.windowServerPreferencesPath) == nil)
        }
    }

    @Test func removeKeepsSharedVendorDir() throws {
        let setup = try Setup()
        try setup.overrides.install(Self.contents(Self.dell), for: Self.dell)
        try setup.overrides.install(Self.contents(Self.otherDell), for: Self.otherDell)
        let vendorDir = setup.file(Self.dell).deletingLastPathComponent()

        _ = try setup.executor.execute(InstallPlan(actions: [.remove(vendorID: 0x10AC, productID: 0xA132)]))
        #expect(setup.overrides.files == ["DisplayVendorID-10ac", "DisplayVendorID-10ac/DisplayProductID-a133"])

        _ = try setup.executor.execute(InstallPlan(actions: [.remove(vendorID: 0x10AC, productID: 0xA133)]))
        #expect(!FileManager.default.fileExists(atPath: vendorDir.path))
        for (folder, product) in [(Self.stamp, "a132"), ("\(Self.stamp)-2", "a133")] {
            let backup = setup.backups.appendingPathComponent("\(folder)/DisplayVendorID-10ac/DisplayProductID-\(product)")
            #expect(FileManager.default.fileExists(atPath: backup.path))
        }
    }

    @Test func removingAMissingFileDoesNothing() throws {
        let setup = try Setup()
        #expect(try setup.executor.execute(InstallPlan(actions: [.remove(vendorID: 0x10AC, productID: 0xA132)])) == [])
        #expect(!FileManager.default.fileExists(atPath: setup.backups.path))
    }

    @Test func sameSecondBackupsDontCollide() throws {
        let setup = try Setup()
        let first = try Self.contents(Self.acer, width: 1024)
        let second = try Self.contents(Self.acer, width: 1280)
        try setup.overrides.install(first, for: Self.acer)
        _ = try setup.executor.execute(InstallPlan(actions: [Self.write(Self.acer, second)]))
        _ = try setup.executor.execute(InstallPlan(actions: [Self.write(Self.acer, Self.contents(Self.acer))]))

        let path = "DisplayVendorID-472/DisplayProductID-eaa"
        #expect(try Data(contentsOf: setup.backups.appendingPathComponent("\(Self.stamp)/\(path)")) == first)
        #expect(try Data(contentsOf: setup.backups.appendingPathComponent("\(Self.stamp)-2/\(path)")) == second)
    }

    @Test func setsDisplayResolutionEnabled() throws {
        let setup = try Setup()
        let log = try setup.executor.execute(InstallPlan(enableDisplayResolution: true))
        #expect(WindowServerPreferences.displayResolutionEnabled(path: setup.executor.windowServerPreferencesPath) == true)
        #expect(log == ["DisplayResolutionEnabled set to true"])
    }

    @Test func planResultParsesExecutorLog() throws {
        let setup = try Setup()
        try setup.overrides.install(Self.contents(Self.acer, width: 1280), for: Self.acer)
        try setup.overrides.install(Self.contents(Self.dell), for: Self.dell)
        let plan = InstallPlan(actions: [Self.write(Self.acer, try Self.contents(Self.acer)),
                                         .remove(vendorID: Self.dell.vendorID, productID: Self.dell.productID)],
                               enableDisplayResolution: true)

        let result = PlanResult(log: try setup.executor.execute(plan))

        let backup = { (target: DisplayModelID) in
            setup.backups.appendingPathComponent("\(Self.stamp)/DisplayVendorID-\(String(target.vendorID, radix: 16))/DisplayProductID-\(String(target.productID, radix: 16))").path
        }
        #expect(result == PlanResult(written: [setup.file(Self.acer).path], removed: [setup.file(Self.dell).path],
                                     backups: [backup(Self.acer), backup(Self.dell)], enabledDisplayResolution: true))
    }

    @Test func planResultKeepsPathsWithSpacesAndTo() {
        let result = PlanResult(log: ["backed up /a to b/Overrides/DisplayVendorID-472/DisplayProductID-eaa to /x to y/Backups/1/DisplayVendorID-472/DisplayProductID-eaa",
                                      "unrelated line"])
        #expect(result.backups == ["/x to y/Backups/1/DisplayVendorID-472/DisplayProductID-eaa"])
    }
}
