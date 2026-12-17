import Foundation
import Testing
@testable import DPIManager

struct AppBundleTests {
    private let app = URL(fileURLWithPath: "/Applications/DPIManager.app", isDirectory: true)

    @Test func helperBundleMapsToItsApp() {
        let helper = app.appendingPathComponent("Contents/Library/LoginItems/DPIManagerWatcher.app", isDirectory: true)
        #expect(AppBundle.appURL(forBundleAt: helper).path == "/Applications/DPIManager.app")
    }

    @Test func appBundleMapsToItself() {
        #expect(AppBundle.appURL(forBundleAt: app) == app)
    }

    @Test func helperExecutableIsInsideTheApp() {
        #expect(AppBundle.helperExecutableURL(inApp: app).path
            == "/Applications/DPIManager.app/Contents/Library/LoginItems/DPIManagerWatcher.app/Contents/MacOS/DPIManagerWatcher")
    }

    @Test func helperExecutableMapsBackToTheApp() {
        let helperBundle = AppBundle.helperExecutableURL(inApp: app)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        #expect(AppBundle.appURL(forBundleAt: helperBundle).path == app.path)
    }
}
