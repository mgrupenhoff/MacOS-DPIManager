import Foundation
import AppKit
import IOKit
import Testing
@testable import DPIManager

struct WatcherTests {
    /// Collects what jobs, loggers and callbacks report, in order.
    private final class Recorder: @unchecked Sendable {
        var events: [String] = []
    }

    /// A job that records its name when it runs.
    private struct RecordingJob: WatcherJob {
        let name: String
        let recorder: Recorder
        func run(_ config: ProfileConfig) { recorder.events.append(name) }
    }

    private struct LoadError: LocalizedError {
        var errorDescription: String? { "config.json: displays[0].productID: missing value" }
    }

    private static let offConfig = ProfileConfig(displays: [], settings: AppSettings(dithering: .off))
    private static let systemConfig = ProfileConfig(displays: [])

    // MARK: - runOnce

    @Test func runOnceSkipsOnLoadError() {
        let recorder = Recorder()
        var logs: [String] = []
        var removals = 0

        let result = Watcher.runOnce(loadConfig: { throw LoadError() },
                                     jobs: [RecordingJob(name: "job", recorder: recorder)],
                                     removePlist: { removals += 1 }, log: { logs.append($0) })

        #expect(result == .continueWatching)
        #expect(removals == 0)
        #expect(recorder.events.isEmpty)
        #expect(logs.contains { $0.contains("displays[0].productID: missing value") })
    }

    @Test func runOnceSkipsMissingOrMalformedConfig() throws {
        let folder = try TempRoot()
        let missing = folder.url.appendingPathComponent("config.json")
        let malformed = folder.url.appendingPathComponent("malformed.json")
        try Data("{\"displays\": [".utf8).write(to: malformed)

        for url in [missing, malformed] {
            var logs: [String] = []
            var removals = 0
            let result = Watcher.runOnce(loadConfig: { try Watcher.loadConfig(from: url) }, jobs: [],
                                         removePlist: { removals += 1 }, log: { logs.append($0) })
            #expect(result == .continueWatching)
            #expect(removals == 0)
            #expect(logs.count == 1)
        }
    }

    @Test func runOnceExitsWithoutJobs() {
        let recorder = Recorder()
        var removals = 0

        let result = Watcher.runOnce(loadConfig: { Self.systemConfig },
                                     jobs: [RecordingJob(name: "job", recorder: recorder)],
                                     removePlist: { removals += 1 }, log: { _ in })

        #expect(result == .exit(0))
        #expect(removals == 1)
        #expect(recorder.events.isEmpty)
    }

    @Test func runOnceRunsJobsInOrder() {
        let recorder = Recorder()
        var removals = 0

        let result = Watcher.runOnce(loadConfig: { Self.offConfig },
                                     jobs: [RecordingJob(name: "first", recorder: recorder),
                                            RecordingJob(name: "second", recorder: recorder)],
                                     removePlist: { removals += 1 }, log: { _ in })

        #expect(result == .continueWatching)
        #expect(recorder.events == ["first", "second"])
        #expect(removals == 0)
    }

    // MARK: - DitheringJob

    @Test func ditheringJobOffSetsFalse() {
        let framebuffers = [
            Framebuffer(registryID: 1, isExternal: false, ditherEnabled: true),
            Framebuffer(registryID: 2, isExternal: true, ditherEnabled: false),
            Framebuffer(registryID: 3, isExternal: true, ditherEnabled: true),
        ]
        var calls: [String] = []
        var logs: [String] = []
        let environment = Dithering.Environment(framebuffers: { framebuffers }, setDither: { id, enabled in
            calls.append("\(id) \(enabled)")
            return id == 3 ? KERN_FAILURE : KERN_SUCCESS
        })

        DitheringJob(environment: environment, log: { logs.append($0) }).run(Self.offConfig)

        #expect(calls == ["1 false", "3 false"])
        #expect(logs.count == 2)
        #expect(logs.first?.contains("built-in") == true)
        #expect(logs.last?.contains("external") == true)
        #expect(logs.last?.contains("Couldn't") == true)
    }

    @Test func ditheringJobSystemDoesNothing() {
        var touched = false
        var logs: [String] = []
        let environment = Dithering.Environment(
            framebuffers: { touched = true; return [Framebuffer(registryID: 1, isExternal: false, ditherEnabled: false)] },
            setDither: { _, _ in touched = true; return KERN_SUCCESS }
        )

        DitheringJob(environment: environment, log: { logs.append($0) }).run(Self.systemConfig)

        #expect(!touched)
        #expect(logs.isEmpty)
    }

    // MARK: - Debouncer

    @Test func debouncerCoalesces() async throws {
        let queue = DispatchQueue(label: "WatcherTests.debouncer")
        let recorder = Recorder()
        var fireTimes: [ContinuousClock.Instant] = []
        let debouncer = Debouncer(delay: 0.15, queue: queue) { reasons in
            fireTimes.append(.now)
            recorder.events = reasons
        }

        var lastSignal = ContinuousClock.now
        for index in 0..<5 {
            lastSignal = .now
            debouncer.signal(index.isMultiple(of: 2) ? "display reconfigured" : "screens woke")
            // Blocking, not `Task.sleep`: on a cooperative pool busy with parallel tests, an async
            // sleep can overshoot the 150 ms delay and split the burst. `usleep`, since
            // `Thread.sleep` is unavailable in async code under Swift 6.
            usleep(10_000)
        }
        try await Task.sleep(for: .milliseconds(450))

        let fired = queue.sync { fireTimes }
        #expect(fired.count == 1)
        #expect(try #require(fired.first) - lastSignal >= .milliseconds(150))
        #expect(queue.sync { recorder.events } == ["display reconfigured", "screens woke"])
    }

    // MARK: - waitForExecutable

    @Test func executableReplaced() {
        var checks = 0
        var sleeps: [TimeInterval] = []

        let change = Watcher.waitForExecutable(at: "/Applications/DPIManager.app/Contents/MacOS/DPIManager",
                                               exists: { _ in checks += 1; return checks == 3 },
                                               sleep: { sleeps.append($0) })

        #expect(change == .replaced)
        #expect(sleeps == [1, 1])
    }

    @Test func executableRemoved() {
        var sleeps: [TimeInterval] = []

        let change = Watcher.waitForExecutable(at: "/Applications/DPIManager.app/Contents/MacOS/DPIManager",
                                               attempts: 3, exists: { _ in false }, sleep: { sleeps.append($0) })

        #expect(change == .removed)
        #expect(sleeps.count == 3)
    }

    @Test func quitGuardAllowsOnlySessionEndingQuits() {
        #expect(!QuitGuard.allowsQuit(reason: nil, sessionIsEnding: false))
        #expect(!QuitGuard.allowsQuit(reason: OSType(kAEQuitApplication), sessionIsEnding: false))
        for reason in [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart,
                       kAEShowShutdownDialog, kAEShutDown] {
            #expect(QuitGuard.allowsQuit(reason: OSType(reason), sessionIsEnding: false))
        }
        #expect(QuitGuard.allowsQuit(reason: nil, sessionIsEnding: true))
    }
}
