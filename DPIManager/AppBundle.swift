import Foundation

/// The DPIManager app bundle and the watcher helper inside it. The watcher runs from a copy of
/// the app's executable in its own bundle (built by the "Embed watcher helper" build phase), so
/// Launch Services sees a separate background-only app and opening DPIManager still shows its
/// window while the watcher runs.
enum AppBundle {
    static let helperPath = "Contents/Library/LoginItems/DPIManagerWatcher.app"
    static let helperExecutableName = "DPIManagerWatcher"

    /// The app's bundle, also when this process is the watcher helper.
    static let app = Bundle(url: appURL(forBundleAt: Bundle.main.bundleURL)) ?? Bundle.main

    /// The app's bundle identifier, also in the watcher helper.
    static var bundleID: String? { app.bundleIdentifier }

    /// The app bundle containing `url` when `url` is the watcher helper, else `url` itself.
    /// Symlinks are resolved first, so a helper reached through one is still recognized.
    static func appURL(forBundleAt url: URL) -> URL {
        let path = url.resolvingSymlinksInPath().path
        guard path.hasSuffix("/" + helperPath) else { return url }
        return URL(fileURLWithPath: String(path.dropLast(helperPath.count + 1)), isDirectory: true)
    }

    /// The watcher helper's executable inside the app at `appURL`.
    static func helperExecutableURL(inApp appURL: URL) -> URL {
        appURL.appendingPathComponent(helperPath, isDirectory: true)
            .appendingPathComponent("Contents/MacOS/\(helperExecutableName)")
    }
}
