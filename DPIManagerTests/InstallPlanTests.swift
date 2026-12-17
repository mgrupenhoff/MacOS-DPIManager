import Foundation
import Testing
@testable import DPIManager

struct InstallPlanTests {
    private static func profile(_ productID: UInt32, sizes: [PixelSize] = [PixelSize(width: 1600, height: 900)]) -> DisplayProfile {
        DisplayProfile(vendorID: 0x472, productID: productID, sizes: .init(extra: sizes))
    }

    @Test func planRoundTripsAsJSON() throws {
        let plan = InstallPlan(actions: [.write(vendorID: 0x472, productID: 0xEAA, contents: Data("x".utf8)),
                                         .remove(vendorID: 0x10AC, productID: 0xA132)],
                               enableDisplayResolution: true)
        #expect(try JSONDecoder().decode(InstallPlan.self, from: JSONEncoder().encode(plan)) == plan)
    }

    @Test func installSkipsIdenticalWritesMissingAndDifferent() throws {
        let root = try TempRoot()
        let identical = Self.profile(1), missing = Self.profile(2), different = Self.profile(3)
        try root.install(identical.fileContents(), for: identical)
        try root.install(Self.profile(3, sizes: [PixelSize(width: 1280, height: 720)]).fileContents(), for: different)

        let plan = try InstallPlan.install([identical, missing, different], root: root.url, displayResolutionEnabled: true)
        #expect(plan.actions == [
            .write(vendorID: 0x472, productID: 2, contents: try missing.fileContents()),
            .write(vendorID: 0x472, productID: 3, contents: try different.fileContents()),
        ])
        #expect(!plan.enableDisplayResolution)
    }

    @Test(arguments: [(Bool?.some(true), false), (false, true), (nil, true)])
    func displayResolutionOnlyWhenNotEnabled(current: Bool?, expected: Bool) throws {
        let root = try TempRoot()
        #expect(try InstallPlan.install([], root: root.url, displayResolutionEnabled: current).enableDisplayResolution == expected)
    }

    @Test func emptyPlanIsEmpty() {
        #expect(InstallPlan().isEmpty)
        #expect(!InstallPlan(enableDisplayResolution: true).isEmpty)
        #expect(!InstallPlan(actions: [.remove(vendorID: 1, productID: 2)]).isEmpty)
    }

    @Test func readsAndEnablesDisplayResolution() throws {
        let root = try TempRoot()
        let path = root.url.appendingPathComponent("com.apple.windowserver").path  // like the real domain: no .plist
        #expect(WindowServerPreferences.displayResolutionEnabled(path: path) == nil)
        try WindowServerPreferences.enableDisplayResolution(path: path)
        #expect(WindowServerPreferences.displayResolutionEnabled(path: path) == true)
    }
}
