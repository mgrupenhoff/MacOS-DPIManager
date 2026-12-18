import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import DPIManager

@MainActor
struct AppModelTests {
    private nonisolated static func size(_ width: UInt32, _ height: UInt32) -> PixelSize {
        PixelSize(width: width, height: height)
    }

    private nonisolated static func display(id: CGDirectDisplayID, name: String, vendor: UInt32, product: UInt32,
                                native: PixelSize? = size(1920, 1080), builtin: Bool = false,
                                currentMode: DisplayMode? = nil, modes: [DisplayMode] = [],
                                isMirrored: Bool = false) -> Display {
        Display(id: id, vendorID: vendor, productID: product, name: name,
                nativeSize: native, isBuiltin: builtin, isMain: false, currentMode: currentMode,
                physicalWidthMM: 344, modes: modes, isMirrored: isMirrored)
    }

    private nonisolated static func hiDPI(_ width: UInt32, _ height: UInt32, rate: Double = 60) -> DisplayMode {
        DisplayMode(pointSize: size(width, height), pixelSize: size(width * 2, height * 2), refreshRate: rate)
    }

    private nonisolated static func oneX(_ width: UInt32, _ height: UInt32, rate: Double = 60) -> DisplayMode {
        DisplayMode(pointSize: size(width, height), pixelSize: size(width, height), refreshRate: rate)
    }

    private nonisolated static let builtin = display(id: 1, name: "Built-in", vendor: 0x610, product: 0xA050,
                                         native: size(3024, 1964), builtin: true)
    private nonisolated static let acer = display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA)
    private nonisolated static let dell = display(id: 3, name: "Dell", vendor: 0x10AC, product: 0xA132, native: size(3440, 1440))
    private nonisolated static let other = display(id: 4, name: "Other", vendor: 0x1234, product: 0x5678)

    /// Waits for the runner until `open()`, so a test can look at the model while an install is in flight.
    private actor Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    /// Records the plans it is given, then cancels, fails, or carries them out against the temp roots.
    private final class FakeRunner: @unchecked Sendable {
        enum Behavior { case execute, cancel, fail(String) }

        private let lock = NSLock()
        private var recorded: [InstallPlan] = []
        private let behavior: Behavior
        private let gate: Gate?
        private let executor: PlanExecutor

        init(_ behavior: Behavior, gate: Gate? = nil, overrides: URL, scratch: URL) {
            self.behavior = behavior
            self.gate = gate
            executor = PlanExecutor(root: overrides, backupsRoot: scratch.appendingPathComponent("Backups"),
                                    windowServerPreferencesPath: scratch.appendingPathComponent("com.apple.windowserver").path)
        }

        var plans: [InstallPlan] { lock.withLock { recorded } }

        func run(_ plan: InstallPlan) async throws -> [String] {
            lock.withLock { recorded.append(plan) }
            await gate?.wait()
            switch behavior {
            case .execute: return try executor.execute(plan)
            case .cancel: throw PrivilegedRunnerError.canceled
            case .fail(let message): throw PrivilegedRunnerError.failed(message)
            }
        }
    }

    @MainActor private final class DisplaySource {
        var displays: [Display]
        init(_ displays: [Display]) { self.displays = displays }
    }

    @MainActor private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    @MainActor private final class FakeModeSwitcher {
        struct Call: Equatable {
            let displayID: CGDirectDisplayID
            let mode: DisplayMode
        }

        var calls: [Call] = []
        var error: Error?
        var onSwitch: ((CGDirectDisplayID, DisplayMode) -> Void)?

        func setMode(_ displayID: CGDirectDisplayID, to mode: DisplayMode) throws {
            calls.append(Call(displayID: displayID, mode: mode))
            if let error { throw error }
            onSwitch?(displayID, mode)
        }
    }

    /// A controllable sleep fake for testing the revert timer without real delays.
    private actor FakeSleep {
        private(set) var delays: [TimeInterval] = []
        private(set) var wasCancelled = false
        private let immediate: Bool
        private var started = false
        private var startWaiters: [CheckedContinuation<Void, Never>] = []
        private var cancelWaiters: [CheckedContinuation<Void, Never>] = []

        init(immediate: Bool) {
            self.immediate = immediate
        }

        func sleep(_ delay: TimeInterval) async throws {
            delays.append(delay)
            started = true
            startWaiters.forEach { $0.resume() }
            startWaiters = []
            if immediate { return }
            try await withTaskCancellationHandler {
                try await Task.sleep(for: .seconds(600))
            } onCancel: {
                Task { await self.markCancelled() }
            }
        }

        func waitUntilStarted() async {
            if started { return }
            await withCheckedContinuation { startWaiters.append($0) }
        }

        func waitUntilCancelled() async {
            if wasCancelled { return }
            await withCheckedContinuation { cancelWaiters.append($0) }
        }

        private func markCancelled() {
            wasCancelled = true
            cancelWaiters.forEach { $0.resume() }
            cancelWaiters = []
        }
    }

    /// An AppModel over temp config and overrides roots. Nothing here touches /Library.
    @MainActor private final class Setup {
        let scratch: TempRoot
        let overrides: TempRoot
        let configURL: URL
        let runner: FakeRunner
        let switcher = FakeModeSwitcher()
        private let source: DisplaySource
        private let clock: Clock
        let model: AppModel

        var displays: [Display] {
            get { source.displays }
            set { source.displays = newValue }
        }

        var now: Date {
            get { clock.now }
            set { clock.now = newValue }
        }

        var configData: Data? { try? Data(contentsOf: configURL) }

        init(displays: [Display] = [AppModelTests.builtin, AppModelTests.acer, AppModelTests.dell],
             config: String? = "config.json", displayResolutionEnabled: Bool? = true,
             runner behavior: FakeRunner.Behavior = .execute, gate: Gate? = nil,
             now: Date = Date(timeIntervalSinceReferenceDate: 1_000),
             sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) throws {
            scratch = try TempRoot()
            overrides = try TempRoot()
            configURL = scratch.url.appendingPathComponent("config.json")
            let source = DisplaySource(displays)
            self.source = source
            let clock = Clock(now)
            self.clock = clock
            runner = FakeRunner(behavior, gate: gate, overrides: overrides.url, scratch: scratch.url)
            if let config {
                try FileManager.default.copyItem(at: Fixtures.url(config), to: configURL)
            }
            let configURL = configURL
            let runner = runner
            let switcher = switcher
            switcher.onSwitch = { id, mode in
                source.displays = source.displays.map { display in
                    guard display.id == id else { return display }
                    return AppModelTests.display(id: display.id, name: display.name, vendor: display.vendorID,
                                                 product: display.productID, native: display.nativeSize,
                                                 builtin: display.isBuiltin, currentMode: mode,
                                                 modes: display.modes, isMirrored: display.isMirrored)
                }
            }
            model = AppModel(environment: .init(configURL: configURL, root: overrides.url,
                                                displays: { source.displays },
                                                displayResolutionEnabled: { displayResolutionEnabled },
                                                runner: { try await runner.run($0) },
                                                setMode: { try switcher.setMode($0, to: $1) },
                                                now: { clock.now },
                                                sleep: sleep))
            model.refresh()
        }

        func editor(_ display: Display) throws -> ProfileEditor {
            try #require(model.editor(for: display))
        }

        func installFixture(_ name: String, for display: Display) throws {
            try overrides.install(Data(contentsOf: Fixtures.url(name)), for: display)
        }

        func writeConfig(_ text: String) throws {
            try Data(text.utf8).write(to: configURL)
        }

        /// Waits (bounded) for a gated runner call to be in flight.
        func waitUntilBusy() async throws {
            for _ in 0..<1000 where !model.isBusy { await Task.yield() }
            try #require(model.isBusy)
        }

        func loadConfig() throws -> ProfileConfig {
            try ProfileConfig.load(from: configURL)
        }
    }

    // MARK: Displays and selection

    @Test func defaultSelectionSkipsTheBuiltInDisplay() throws {
        let setup = try Setup()
        #expect(setup.model.selectedID == Self.acer.id)
        #expect(setup.model.displays == [Self.builtin, Self.acer, Self.dell])

        let onlyBuiltIn = try Setup(displays: [Self.builtin])
        #expect(onlyBuiltIn.model.selectedID == Self.builtin.id)
    }

    @Test func refreshKeepsASelectionThatIsStillConnected() throws {
        let setup = try Setup()
        setup.model.selectedID = Self.dell.id
        setup.model.refresh()
        #expect(setup.model.selectedID == Self.dell.id)

        setup.displays = [Self.builtin, Self.acer]
        setup.model.refresh()
        #expect(setup.model.selectedID == Self.acer.id)
    }

    @Test func aReplugSelectsTheChosenMonitorAgain() throws {
        let setup = try Setup()
        setup.model.selectedID = Self.dell.id
        setup.displays = [Self.builtin, Self.acer]
        setup.model.refresh()
        #expect(setup.model.selectedID == Self.acer.id)

        setup.displays = [Self.builtin, Self.acer, Self.dell]
        setup.model.refresh()
        #expect(setup.model.selectedID == Self.dell.id)
    }

    @Test func withoutAChoiceAMonitorPluggedInIsSelected() throws {
        let setup = try Setup()
        setup.displays = [Self.builtin]
        setup.model.refresh()
        #expect(setup.model.selectedID == Self.builtin.id)

        setup.displays = [Self.builtin, Self.acer]
        setup.model.refresh()
        #expect(setup.model.selectedID == Self.acer.id)
    }

    @Test func builtInDisplaysHaveNoEditor() throws {
        let setup = try Setup()
        #expect(setup.model.editor(for: Self.builtin) == nil)
        #expect(setup.model.editor(for: Self.acer)?.saved != nil)
    }

    @Test func displaysOfOneModelShareAnEditor() throws {
        let second = Self.display(id: 9, name: "Acer", vendor: 0x472, product: 0xEAA)
        let setup = try Setup(displays: [Self.acer, second, Self.dell])
        #expect(setup.model.editor(for: Self.acer) === setup.model.editor(for: second))
        #expect(setup.model.sharesModel(Self.acer) && setup.model.sharesModel(second))
        #expect(!setup.model.sharesModel(Self.dell))
    }

    // MARK: Saved status

    @Test func statusComparesTheSavedProfileWithTheInstalledFile() throws {
        let setup = try Setup(displays: [Self.acer, Self.dell, Self.other, Self.display(id: 5, name: "New", vendor: 1, product: 2)])
        try setup.installFixture("acer.plist", for: Self.acer)
        try setup.installFixture("dell-preset-3440x1440.plist", for: Self.dell)
        try setup.installFixture("acer.plist", for: Self.other)
        setup.model.refresh()

        #expect(setup.model.savedStatus(for: Self.acer) == .current)
        #expect(setup.model.savedStatus(for: Self.dell) == .differs)
        #expect(setup.model.savedStatus(for: Self.other) == .unmanaged)
        #expect(setup.model.savedStatus(for: setup.displays[3]) == .notInstalled)
    }

    @Test func aGarbageFileIsAnError() throws {
        let setup = try Setup()
        try setup.overrides.install(Data("<plist".utf8), for: Self.acer)
        setup.model.refresh()

        guard case .error(let message) = setup.model.savedStatus(for: Self.acer) else {
            Issue.record("expected an error status, got \(setup.model.savedStatus(for: Self.acer))")
            return
        }
        #expect(message.hasPrefix("The installed file doesn't parse ("))
    }

    @Test func aBrokenSavedProfileIsAnErrorEvenWithoutAFile() throws {
        let setup = try Setup(config: nil)
        try setup.writeConfig(#"{"displays": [{"vendorID": "0x472", "productID": "0xeaa", "nativeSize": "1920x1080"}]}"#)
        setup.model.refresh()

        guard case .error = setup.model.savedStatus(for: Self.acer) else {
            Issue.record("expected an error status, got \(setup.model.savedStatus(for: Self.acer))")
            return
        }
        #expect(setup.model.savedStatus(for: Self.dell) == .notInstalled)
    }

    @Test func everyStatusSaysConfigDoesNotLoadWhileItDoesNot() throws {
        let setup = try Setup(config: nil)
        try setup.writeConfig("{ not json")
        setup.model.refresh()

        for display in [Self.acer, Self.dell] {
            #expect(setup.model.savedStatus(for: display) == .error("config.json doesn't load"))
        }
    }

    @Test func statusesAreRefreshedAfterACanceledRun() async throws {
        let setup = try Setup(runner: .cancel)
        try setup.installFixture("acer.plist", for: Self.acer)
        setup.model.refresh()
        #expect(setup.model.savedStatus(for: Self.acer) == .current)

        try setup.installFixture("dell.plist", for: Self.acer)
        let editor = try setup.editor(Self.acer)
        editor.setChecked(Self.size(1200, 675), true)
        await setup.model.install(editor)

        #expect(setup.model.savedStatus(for: Self.acer) == .differs)
    }

    @Test func aCleanNewEditorPicksUpALaterDetectedNativeSize() throws {
        let undetected = Self.display(id: 6, name: "Mystery", vendor: 7, product: 8, native: nil)
        let setup = try Setup(displays: [undetected], config: nil)
        let editor = try setup.editor(undetected)
        #expect(editor.needsNativeSize)

        let detected = Self.display(id: 6, name: "Mystery", vendor: 7, product: 8)
        setup.displays = [detected]
        setup.model.refresh()

        let replacement = try setup.editor(detected)
        #expect(replacement.draft == DisplayProfile.defaultProfile(for: detected) && !replacement.needsNativeSize)
    }

    @Test func aDirtyNewEditorKeepsItsDraftWhenTheNativeSizeIsDetected() throws {
        let undetected = Self.display(id: 6, name: "Mystery", vendor: 7, product: 8, native: nil)
        let setup = try Setup(displays: [undetected], config: nil)
        let editor = try setup.editor(undetected)
        editor.customSizesText = "1280x720"
        let draft = editor.draft

        setup.displays = [Self.display(id: 6, name: "Mystery", vendor: 7, product: 8)]
        setup.model.refresh()

        #expect(setup.model.editor(for: setup.displays[0]) === editor && editor.draft == draft)
    }

    @Test func aSavedProfileWithoutAFileIsNotInstalled() throws {
        let setup = try Setup()
        #expect(setup.model.savedStatus(for: Self.acer) == .notInstalled)
    }

    @Test func anUnreadableFileIsAnErrorForThatDisplayOnly() throws {
        let setup = try Setup()
        try setup.installFixture("acer.plist", for: Self.acer)
        let dellFile = DisplayOverride.fileURL(vendorID: Self.dell.vendorID, productID: Self.dell.productID,
                                               root: setup.overrides.url)
        try FileManager.default.createDirectory(at: dellFile, withIntermediateDirectories: true)
        setup.model.refresh()

        guard case .error = setup.model.savedStatus(for: Self.dell) else {
            Issue.record("expected an error status, got \(setup.model.savedStatus(for: Self.dell))")
            return
        }
        #expect(setup.model.savedStatus(for: Self.acer) == .current)
    }

    // MARK: Primary action

    @Test func anIdenticalFileStillNeedsAnInstallWhileHiDPIIsOff() throws {
        let setup = try Setup(displayResolutionEnabled: nil)
        try setup.installFixture("acer.plist", for: Self.acer)
        #expect(setup.model.primaryAction(for: try setup.editor(Self.acer)) == .install)
    }

    @Test func anIdenticalFileWithoutASavedProfileOnlyNeedsSaving() throws {
        let setup = try Setup(displays: [Self.acer], config: nil)
        let editor = try setup.editor(Self.acer)
        try setup.overrides.install(editor.draft.fileContents(), for: Self.acer)
        #expect(setup.model.primaryAction(for: editor) == .saveProfile)
    }

    @Test func anInstalledSavedProfileIsUpToDate() throws {
        let setup = try Setup()
        try setup.installFixture("acer.plist", for: Self.acer)
        #expect(setup.model.primaryAction(for: try setup.editor(Self.acer)) == .upToDate)
    }

    @Test func aMissingFileOffersInstall() throws {
        let setup = try Setup()
        #expect(setup.model.primaryAction(for: try setup.editor(Self.acer)) == .install)
    }

    @Test func aBlockingReasonDisablesTheAction() throws {
        let unknown = Self.display(id: 6, name: "Mystery", vendor: 7, product: 8, native: nil)
        let setup = try Setup(displays: [unknown], config: nil)
        let editor = try setup.editor(unknown)
        let reason = try #require(editor.blockingReason)
        #expect(setup.model.primaryAction(for: editor) == .disabled(reason))
    }

    // MARK: Install

    @Test func installRunsThePlanThenSavesTheProfile() async throws {
        let setup = try Setup(displays: [Self.dell], config: nil, displayResolutionEnabled: nil)
        let editor = try setup.editor(Self.dell)
        let draft = editor.draft

        await setup.model.install(editor)

        let result = try #require(setup.model.lastInstall)
        #expect(result.enabledDisplayResolution)
        #expect(result.written.count == 1)
        #expect(setup.runner.plans.count == 1)
        #expect(try setup.loadConfig().displays == [draft])
        #expect(editor.saved == draft && !editor.needsSave)
        #expect(setup.model.savedStatus(for: Self.dell) == .current)
        #expect(setup.model.error(for: editor) == nil && !setup.model.isBusy)
    }

    @Test func installingAnUnchangedProfileLeavesConfigJSONByteIdentical() async throws {
        let setup = try Setup(displayResolutionEnabled: nil)
        try setup.installFixture("dell.plist", for: Self.dell)
        let before = try #require(setup.configData)

        await setup.model.install(try setup.editor(Self.dell))

        #expect(setup.model.lastInstall != nil)
        #expect(setup.configData == before)
    }

    @Test func aCanceledInstallLeavesConfigJSONByteIdentical() async throws {
        let setup = try Setup(runner: .cancel)
        let editor = try setup.editor(Self.acer)
        editor.setChecked(Self.size(1200, 675), true)
        let draftBeforeInstall = editor.draft
        let before = try #require(setup.configData)

        await setup.model.install(editor)

        #expect(setup.model.lastInstall == nil)
        #expect(editor.draft == draftBeforeInstall)
        #expect(setup.model.error(for: editor) == "Canceled.")
        #expect(setup.configData == before)
        #expect(editor.needsSave && editor.saved != editor.draft)
        #expect(setup.runner.plans.count == 1 && !setup.model.isBusy)
        #expect(setup.overrides.files.isEmpty)
    }

    @Test func aFailedInstallReportsTheErrorAndChangesNothing() async throws {
        let setup = try Setup(runner: .fail("Disk is full."))
        let before = try #require(setup.configData)

        let dell = try setup.editor(Self.dell)
        await setup.model.install(dell)
        #expect(setup.model.lastInstall == nil)
        #expect(setup.model.error(for: dell) == "Disk is full.")
        #expect(setup.configData == before)
    }

    @Test func aProfileAddedOnDiskAfterLoadingSurvivesAnInstall() async throws {
        let setup = try Setup()
        let editor = try setup.editor(Self.acer)
        editor.setChecked(Self.size(1200, 675), true)

        var config = try setup.loadConfig()
        let added = DisplayProfile(name: "Added", vendorID: 0x1234, productID: 0x5678, nativeSize: Self.size(1920, 1080),
                                   sizes: .init(aspectRatio: .init(minWidth: 1280)))
        config.displays.append(added)
        try config.save(to: setup.configURL)

        await setup.model.install(editor)

        #expect(setup.model.lastInstall != nil)
        let saved = try setup.loadConfig()
        #expect(saved.profile(vendorID: 0x1234, productID: 0x5678) == added)
        #expect(saved.profile(vendorID: 0x472, productID: 0xEAA) == editor.draft)
        #expect(saved.displays.count == 3)
    }

    @Test func installIsRefusedWhileAnotherRunIsInFlight() async throws {
        let gate = Gate()
        let setup = try Setup(gate: gate)
        let editor = try setup.editor(Self.dell)
        try setup.installFixture("dell-preset-3440x1440.plist", for: Self.dell)

        let running = Task { await setup.model.install(editor) }
        try await setup.waitUntilBusy()

        #expect(setup.model.primaryAction(for: editor) != .install)
        await setup.model.install(editor)
        #expect(setup.runner.plans.count == 1)
        await gate.open()
        await running.value
        #expect(setup.model.lastInstall != nil && !setup.model.isBusy)
        #expect(setup.runner.plans.count == 1)
    }

    // MARK: Save

    @Test func savingAProfileWritesItWithoutRunningAPlan() throws {
        let setup = try Setup(displays: [Self.acer], config: nil)
        let editor = try setup.editor(Self.acer)
        editor.setChecked(Self.size(1200, 675), true)
        try setup.overrides.install(editor.draft.fileContents(), for: Self.acer)
        #expect(setup.model.primaryAction(for: editor) == .saveProfile)

        setup.model.saveProfile(editor)

        #expect(try setup.loadConfig().displays == [editor.draft])
        #expect(editor.saved == editor.draft && !editor.needsSave)
        #expect(setup.runner.plans.isEmpty)
    }

    @Test func savingProfileKeepsSettings() throws {
        let setup = try Setup(displays: [Self.acer], config: nil)
        try setup.writeConfig(#"{"version":1,"displays":[],"settings":{"dithering":"off"}}"#)
        setup.model.refresh()

        let editor = try setup.editor(Self.acer)
        try setup.overrides.install(editor.draft.fileContents(), for: Self.acer)
        #expect(setup.model.primaryAction(for: editor) == .saveProfile)

        setup.model.saveProfile(editor)

        let reloaded = try setup.loadConfig()
        #expect(reloaded.displays == [editor.draft])
        #expect(reloaded.settings.dithering == .off)
    }

    @Test func saveIsRefusedWhenTheActionIsNotSave() throws {
        let setup = try Setup(displays: [Self.acer], config: nil)
        let editor = try setup.editor(Self.acer)
        #expect(setup.model.primaryAction(for: editor) == .install)

        setup.model.saveProfile(editor)

        #expect(setup.configData == nil && editor.saved == nil)
    }

    @Test func installIsRefusedWhenThereIsNothingToInstall() async throws {
        let setup = try Setup()
        try setup.installFixture("acer.plist", for: Self.acer)

        await setup.model.install(try setup.editor(Self.acer))
        #expect(setup.model.lastInstall == nil && setup.runner.plans.isEmpty)
    }

    @Test func anInstallThatCantBeSavedStillReportsSuccess() async throws {
        let gate = Gate()
        let setup = try Setup(gate: gate)
        let editor = try setup.editor(Self.dell)
        let saved = editor.saved
        try setup.installFixture("dell-preset-3440x1440.plist", for: Self.dell)

        let running = Task { await setup.model.install(editor) }
        try await setup.waitUntilBusy()
        try setup.writeConfig("{ not json")
        await gate.open()

        await running.value
        #expect(setup.model.lastInstall != nil)
        #expect(setup.model.error(for: editor)?.hasPrefix("The override was installed, but config.json couldn't be saved") == true)
        #expect(setup.model.configError != nil)
        #expect(editor.saved == saved)
    }

    @Test func aRefreshDuringAnInstallStillMarksTheLiveEditorSaved() async throws {
        let gate = Gate()
        let setup = try Setup(gate: gate)
        let original = try setup.editor(Self.dell)
        let installed = original.draft
        try setup.installFixture("dell-preset-3440x1440.plist", for: Self.dell)

        let running = Task { await setup.model.install(original) }
        try await setup.waitUntilBusy()
        try setup.writeConfig(#"{"version": 1, "displays": []}"#)
        setup.model.refresh()
        let live = try setup.editor(Self.dell)
        #expect(live === original)
        await gate.open()

        await running.value
        #expect(setup.model.lastInstall != nil)
        #expect(live.saved == installed)
        #expect(live.draft == installed)
        #expect(!live.isDirty)
        #expect(!live.isEditable)
        #expect(try setup.loadConfig().displays == [installed])
    }

    @Test func aRefreshDuringARemoveKeepsTheLiveEditor() async throws {
        let gate = Gate()
        let setup = try Setup(gate: gate)
        let original = try setup.editor(Self.dell)
        let draft = original.draft
        try setup.installFixture("dell.plist", for: Self.dell)

        let running = Task { await setup.model.remove(original) }
        try await setup.waitUntilBusy()
        try setup.writeConfig(#"{"version": 1, "displays": []}"#)
        setup.model.refresh()
        #expect(try setup.editor(Self.dell) === original)
        await gate.open()

        await running.value
        #expect(original.saved == nil && original.draft == draft)
    }

    @Test func theInstallResultOutlivesTheDisplay() async throws {
        let setup = try Setup()
        await setup.model.install(try setup.editor(Self.dell))
        #expect(setup.model.lastInstall != nil)

        setup.displays = [Self.builtin]
        setup.model.refresh()
        #expect(setup.model.lastInstall != nil)

        setup.model.lastInstall = nil
        #expect(setup.model.lastInstall == nil)
    }

    @Test func aNewRunClearsTheLastInstallResult() async throws {
        let setup = try Setup(runner: .cancel)
        let dell = try setup.editor(Self.dell)
        setup.model.lastInstall = PlanResult(log: [PlanLog.wrote("/old")])
        await setup.model.install(dell)
        #expect(setup.model.lastInstall == nil)
    }

    @Test func errorsBelongToTheirOwnModel() async throws {
        let setup = try Setup(runner: .cancel)
        let acer = try setup.editor(Self.acer), dell = try setup.editor(Self.dell)
        await setup.model.install(acer)
        #expect(setup.model.error(for: acer) == "Canceled." && setup.model.error(for: dell) == nil)

        await setup.model.install(dell)
        #expect(setup.model.error(for: acer) == "Canceled." && setup.model.error(for: dell) == "Canceled.")
    }

    @Test func aModelsNextActionClearsItsError() async throws {
        let setup = try Setup(displays: [Self.acer], config: nil, runner: .cancel)
        let editor = try setup.editor(Self.acer)
        await setup.model.install(editor)
        #expect(setup.model.error(for: editor) == "Canceled.")

        try setup.overrides.install(editor.draft.fileContents(), for: Self.acer)
        setup.model.saveProfile(editor)
        #expect(setup.model.error(for: editor) == nil)
    }

    // MARK: Remove

    @Test func removeDeletesTheProfileButKeepsTheDraft() async throws {
        let setup = try Setup()
        try setup.installFixture("dell.plist", for: Self.dell)
        let editor = try setup.editor(Self.dell)
        let draft = editor.draft

        await setup.model.remove(editor)

        #expect(setup.runner.plans == [InstallPlan(actions: [.remove(vendorID: 0x10AC, productID: 0xA132)])])
        #expect(try setup.loadConfig().profile(vendorID: 0x10AC, productID: 0xA132) == nil)
        #expect(try setup.loadConfig().profile(vendorID: 0x472, productID: 0xEAA) != nil)
        #expect(editor.saved == nil && editor.draft == draft)
        #expect(setup.model.savedStatus(for: Self.dell) == .notInstalled)
        #expect(setup.overrides.files.isEmpty)
    }

    @Test func aCanceledRemoveChangesNothing() async throws {
        let setup = try Setup(runner: .cancel)
        try setup.installFixture("dell.plist", for: Self.dell)
        let before = try #require(setup.configData)

        let dell = try setup.editor(Self.dell)
        await setup.model.remove(dell)
        #expect(setup.model.error(for: dell) == "Canceled.")
        #expect(setup.configData == before)
        #expect(try setup.editor(Self.dell).saved != nil)
    }

    @Test func removeNeedsAnInstalledFile() async throws {
        let setup = try Setup()
        let editor = try setup.editor(Self.dell)
        #expect(!setup.model.canRemove(editor))
        await setup.model.remove(editor)
        #expect(setup.runner.plans.isEmpty)

        try setup.installFixture("dell.plist", for: Self.dell)
        #expect(setup.model.canRemove(editor))
    }

    @Test func removeIsAvailableForAnUnreadableFile() throws {
        let setup = try Setup()
        try setup.overrides.install(Data("garbage".utf8), for: Self.dell)
        setup.model.refresh()
        #expect(setup.model.canRemove(try setup.editor(Self.dell)))
    }

    @Test func removeIsUnavailableWhileConfigDoesNotLoad() throws {
        let setup = try Setup()
        try setup.installFixture("dell.plist", for: Self.dell)
        try setup.writeConfig("{ not json")
        setup.model.refresh()
        #expect(!setup.model.canRemove(try setup.editor(Self.dell)))
    }

    @Test func selectedDisplayFollowsTheSelection() throws {
        let setup = try Setup()
        #expect(setup.model.selectedDisplay?.id == Self.acer.id)
        setup.model.selectedID = Self.builtin.id
        #expect(setup.model.selectedDisplay == Self.builtin)
        setup.model.selectedID = 99
        #expect(setup.model.selectedDisplay == nil)
    }

    // MARK: Refresh

    @Test func refreshKeepsADirtyDraft() throws {
        let setup = try Setup()
        let editor = try setup.editor(Self.acer)
        editor.setChecked(Self.size(1200, 675), true)
        let draft = editor.draft

        setup.displays.append(Self.other)
        setup.model.refresh()
        setup.displays = [Self.builtin]
        setup.model.refresh()

        #expect(setup.model.editor(for: Self.acer) === editor)
        #expect(editor.draft == draft && editor.isDirty)
        #expect(setup.model.selectedID == Self.builtin.id)
    }

    @Test func refreshFollowsConfigChangesMadeOnDisk() throws {
        let setup = try Setup()
        let clean = try setup.editor(Self.dell)
        let dirty = try setup.editor(Self.acer)
        dirty.setChecked(Self.size(1200, 675), true)
        let draft = dirty.draft

        try setup.writeConfig(#"{"version": 1, "displays": []}"#)
        setup.model.refresh()

        #expect(try setup.editor(Self.dell).saved == nil)
        #expect(setup.model.editor(for: Self.dell) !== clean)
        #expect(setup.model.editor(for: Self.acer) === dirty)
        #expect(dirty.saved == nil && dirty.draft == draft)
    }

    // MARK: Unparseable config.json

    @Test func anUnparseableConfigDisablesEveryActionAndLeavesTheFileAlone() async throws {
        let setup = try Setup(config: nil)
        try setup.writeConfig("{ not json")
        setup.model.refresh()
        let before = try #require(setup.configData)
        let acer = try setup.editor(Self.acer), dell = try setup.editor(Self.dell)

        #expect(setup.model.configError?.contains("config.json") == true)
        for editor in [acer, dell] {
            guard case .disabled(let reason) = setup.model.primaryAction(for: editor) else {
                Issue.record("expected a disabled action")
                continue
            }
            #expect(reason.contains("config.json"))
        }

        await setup.model.install(acer)
        setup.model.saveProfile(dell)
        await setup.model.remove(dell)

        #expect(setup.configData == before)
        #expect(setup.runner.plans.isEmpty)
        #expect(dell.saved == nil)
    }

    @Test func fixingTheConfigClearsTheErrorAndKeepsDrafts() throws {
        let setup = try Setup()
        let editor = try setup.editor(Self.acer)
        editor.setChecked(Self.size(1200, 675), true)
        let draft = editor.draft

        try setup.writeConfig("{ not json")
        setup.model.refresh()
        #expect(setup.model.configError != nil)
        #expect(setup.model.editor(for: Self.acer) === editor && editor.draft == draft)

        try FileManager.default.removeItem(at: setup.configURL)
        setup.model.refresh()
        #expect(setup.model.configError == nil)
        #expect(editor.draft == draft)
    }

    @Test func refreshReconcilesOncePerModelPreferringDetectedNativeAndHiDPI() throws {
        let oneX = DisplayMode(pointSize: Self.size(1920, 1080), pixelSize: Self.size(1920, 1080), refreshRate: 60)
        let hiDPI = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800), refreshRate: 60)
        let first = Display(id: 10, vendorID: 0x472, productID: 0xEAA, name: "Acer",
                            nativeSize: Self.size(1920, 1080), isBuiltin: false, isMain: false,
                            currentMode: oneX, physicalWidthMM: 344)
        let second = Display(id: 11, vendorID: 0x472, productID: 0xEAA, name: "Acer",
                             nativeSize: Self.size(1920, 1080), isBuiltin: false, isMain: false,
                             currentMode: hiDPI, physicalWidthMM: 344)
        let setup = try Setup(displays: [first, second], config: nil)
        let editor = try setup.editor(first)
        #expect(editor === (try setup.editor(second)))
        #expect(editor.defaultSize == .size(Self.size(1600, 900)))

        setup.model.refresh()
        #expect(try setup.editor(first) === editor)

        // Detected native size wins over unknown native size regardless of order.
        let unknown = Display(id: 12, vendorID: 0x472, productID: 0xEAA, name: "Acer",
                              nativeSize: nil, isBuiltin: false, isMain: false,
                              currentMode: hiDPI, physicalWidthMM: 344)
        let nativeSetup = try Setup(displays: [first, unknown], config: nil)
        let nativeEditor = try nativeSetup.editor(first)
        #expect(!nativeEditor.needsNativeSize)
        nativeSetup.model.refresh()
        #expect(try nativeSetup.editor(first) === nativeEditor)
    }

    @Test func previewForCorruptUnmanagedOrMalformedInstalledFileShowsFallback() throws {
        let setup = try Setup(displays: [Self.acer], config: nil)
        let editor = try setup.editor(Self.acer)
        try setup.overrides.install(Data("<plist".utf8), for: Self.acer)
        setup.model.refresh()
        #expect(setup.model.savedStatus(for: Self.acer) == .unmanaged)
        #expect(setup.model.preview(for: editor) == OverridePreview(summary: "Will replace the unreadable override file", groups: []))

        let hiDPIOff = try Setup(displays: [Self.acer], config: nil, displayResolutionEnabled: nil)
        try hiDPIOff.overrides.install(Data("<plist".utf8), for: Self.acer)
        #expect(hiDPIOff.model.preview(for: try hiDPIOff.editor(Self.acer))
                == OverridePreview(summary: "Will replace the unreadable override file and turn on HiDPI support", groups: []))

        var plist = try editor.draft.override().propertyList
        plist["scale-resolutions"] = [Data([0, 0, 0, 1, 0, 0])]
        try setup.overrides.install(PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), for: Self.acer)
        #expect(setup.model.preview(for: editor) == OverridePreview(summary: "Will replace the unreadable override file", groups: []))

        // An invalid draft does not claim the installed file is unreadable.
        let invalidSetup = try Setup(displays: [Self.acer], config: nil)
        try invalidSetup.writeConfig(#"{"displays": [{"vendorID": "0x472", "productID": "0xeaa", "raw": "<plist/>", "sizes": {"extra": ["1600x900"]}}]}"#)
        invalidSetup.model.refresh()
        #expect(invalidSetup.model.preview(for: try invalidSetup.editor(Self.acer)) == nil)
    }

    @Test func previewAnnotatesSizesUsingEditorsNativeSize() throws {
        let setup = try Setup(displays: [Self.acer], config: nil)
        try setup.writeConfig(#"{"displays": [{"vendorID": "0x472", "productID": "0xeaa", "sizes": {"extra": ["1600x900"]}}]}"#)
        setup.model.refresh()
        let editor = try setup.editor(Self.acer)
        #expect(editor.draft.nativeSize == nil && editor.nativeSize == Self.size(1920, 1080))

        let installed = DisplayProfile(vendorID: 0x472, productID: 0xEAA, sizes: .init(extra: [Self.size(1280, 720)]))
        try setup.overrides.install(installed.fileContents(), for: Self.acer)
        let preview = try #require(setup.model.preview(for: editor))
        #expect(preview.groups == [
            .init(title: "Added sizes (1)", lines: ["1600×900 · 1.20 px/pt"]),
            .init(title: "Removed sizes (1)", lines: ["1280×720 · 1.50 px/pt"]),
        ])
    }

    @Test func previewIsNilWhileConfigDoesNotLoad() throws {
        let setup = try Setup(config: nil)
        try setup.writeConfig("{ not json")
        setup.model.refresh()
        #expect(setup.model.preview(for: try setup.editor(Self.acer)) == nil)
        #expect(setup.model.preview(for: try setup.editor(Self.dell)) == nil)
    }

    @Test func editorsReceiveInstalledEntryPixelsFromTheOverridesRoot() throws {
        let setup = try Setup(displays: [Self.acer], config: nil)
        #expect(try setup.editor(Self.acer).installedPixels == [])

        let installed = DisplayProfile(vendorID: Self.acer.vendorID, productID: Self.acer.productID,
                                       sizes: .init(extra: [Self.size(1600, 900)]))
        try setup.overrides.install(installed.fileContents(), for: Self.acer)
        setup.model.refresh()
        #expect(try setup.editor(Self.acer).installedPixels == [Self.size(3200, 1800)])

        try setup.overrides.install(Data("not a plist".utf8), for: Self.acer)
        setup.model.refresh()
        #expect(try setup.editor(Self.acer).installedPixels == nil)
    }

    @Test func installAndRemoveRefreshInstalledEntryPixels() async throws {
        let setup = try Setup(displays: [Self.acer], config: nil)
        let editor = try setup.editor(Self.acer)
        #expect(editor.installedPixels == [])

        await setup.model.install(editor)
        #expect(editor.installedPixels == Set(try editor.draft.resolvedSizes().map { PixelSize(width: $0.width * 2, height: $0.height * 2) }))

        await setup.model.remove(editor)
        #expect(editor.installedPixels == [])
    }

    // MARK: Sharp sizes and switching

    @Test func anInstallAwaitsAReplugUntilTheMonitorIsUnplugged() async throws {
        let setup = try Setup(displays: [Self.builtin, Self.acer], config: nil)
        let editor = try setup.editor(Self.acer)
        #expect(!setup.model.isAwaitingReplug(Self.acer))

        await setup.model.install(editor)
        #expect(setup.model.isAwaitingReplug(Self.acer))
        setup.model.refresh()
        #expect(setup.model.isAwaitingReplug(Self.acer))

        setup.displays = [Self.builtin]
        setup.model.refresh()
        setup.displays = [Self.builtin, Self.acer]
        setup.model.refresh()
        #expect(!setup.model.isAwaitingReplug(Self.acer))
    }

    @Test func installedSizesComeFromTheInstalledFile() throws {
        let acerMode = Self.hiDPI(1600, 900)
        let dellMode = Self.hiDPI(2560, 1080)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: acerMode, modes: [acerMode])
        let dell = Self.display(id: 3, name: "Dell", vendor: 0x10AC, product: 0xA132,
                                native: Self.size(3440, 1440), currentMode: dellMode, modes: [dellMode])
        let other = Self.display(id: 4, name: "Other", vendor: 0x1234, product: 0x5678,
                                 currentMode: acerMode, modes: [acerMode])
        let fresh = Self.display(id: 5, name: "New", vendor: 1, product: 2,
                                 currentMode: acerMode, modes: [acerMode])

        let setup = try Setup(displays: [acer, dell, other, fresh])
        try setup.installFixture("acer.plist", for: acer)
        try setup.installFixture("dell-preset-3440x1440.plist", for: dell)
        try setup.installFixture("acer.plist", for: other)
        setup.model.refresh()

        #expect(setup.model.savedStatus(for: acer) == .current)
        let savedSizes = try #require(try setup.editor(acer).saved?.resolvedSizes())
        let acerRows = setup.model.sharpSizes(for: acer).rows
        #expect(acerRows.map(\.size) == savedSizes.sorted { ($0.width, $0.height) < ($1.width, $1.height) })
        #expect(acerRows.filter { $0.mode != nil } == [SharpSizeRow(size: Self.size(1600, 900), mode: acerMode, isCurrent: true)])
        #expect(acerRows.filter { $0.mode == nil }.count == savedSizes.count - 1)

        // A file that differs from the saved profile, or that no profile made, still says what
        // it asks for. Its 3440x1440 entry, no wider than the panel, may be a 1x size.
        #expect(setup.model.savedStatus(for: dell) == .differs)
        #expect(setup.model.sharpSizes(for: dell).rows == [
            SharpSizeRow(size: Self.size(1935, 810), mode: nil, isCurrent: false),
            SharpSizeRow(size: Self.size(2365, 990), mode: nil, isCurrent: false),
            SharpSizeRow(size: Self.size(2560, 1080), mode: dellMode, isCurrent: true),
            SharpSizeRow(size: Self.size(2580, 1080), mode: nil, isCurrent: false),
            SharpSizeRow(size: Self.size(2752, 1152), mode: nil, isCurrent: false),
            SharpSizeRow(size: Self.size(3440, 1440), mode: nil, isCurrent: false),
        ])

        #expect(setup.model.savedStatus(for: other) == .unmanaged)
        #expect(setup.model.sharpSizes(for: other).rows == acerRows)

        #expect(setup.model.savedStatus(for: fresh) == .notInstalled)
        #expect(setup.model.sharpSizes(for: fresh).rows == [SharpSizeRow(size: Self.size(1600, 900), mode: acerMode, isCurrent: true)])
    }

    @Test func sharpSizesFiltersByNativeShapeAndIncludeOdd() throws {
        let mode800 = Self.hiDPI(800, 600)
        let mode1296 = Self.hiDPI(1296, 729)
        let mode1600 = Self.hiDPI(1600, 900)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: mode1600, modes: [mode800, mode1296, mode1600])
        let setup = try Setup(displays: [acer], config: nil)

        let defaultList = setup.model.sharpSizes(for: acer)
        #expect(defaultList.rows == [SharpSizeRow(size: Self.size(1600, 900), mode: mode1600, isCurrent: true)])
        #expect(defaultList.hiddenOddCount == 2 && defaultList.hasToggleableOdd)

        let withOdd = setup.model.sharpSizes(for: acer, includeOdd: true)
        #expect(withOdd.rows == [
            SharpSizeRow(size: Self.size(800, 600), mode: mode800, isCurrent: false),
            SharpSizeRow(size: Self.size(1296, 729), mode: mode1296, isCurrent: false),
            SharpSizeRow(size: Self.size(1600, 900), mode: mode1600, isCurrent: true),
        ])
        #expect(withOdd.hiddenOddCount == 0 && withOdd.hasToggleableOdd)
    }

    @Test func installedEntriesNoWiderThanThePanelAreLeftOut() throws {
        let acerMode = Self.hiDPI(1600, 900)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: acerMode, modes: [acerMode])
        let sizes = DisplayProfile.Sizes(extra: [Self.size(1280, 720), Self.size(1600, 900), Self.size(1920, 1080)])
        let oneXOnly = DisplayProfile(vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
                                      sizes: sizes, variants: [DisplayOverride.Variant(scale: 1, flags: [])])
        let setup = try Setup(displays: [acer], config: nil)
        try ProfileConfig(displays: [oneXOnly]).save(to: setup.configURL)
        try setup.overrides.install(oneXOnly.fileContents(), for: acer)
        setup.model.refresh()

        // 1x entries no wider than the panel may only be 1x sizes, so nothing shows as missing.
        #expect(setup.model.savedStatus(for: acer) == .current)
        #expect(setup.model.sharpSizes(for: acer).rows == [
            SharpSizeRow(size: Self.size(1600, 900), mode: acerMode, isCurrent: true),
        ])

        // A flagged 2x variant still marks unoffered installed sizes.
        let flaggedTwoX = DisplayProfile(vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
                                         sizes: sizes, variants: [DisplayOverride.Variant(scale: 2, flags: [0x9, 0x200000])])
        try ProfileConfig(displays: [flaggedTwoX]).save(to: setup.configURL)
        try setup.overrides.install(flaggedTwoX.fileContents(), for: acer)
        setup.model.refresh()

        #expect(setup.model.savedStatus(for: acer) == .current)
        #expect(setup.model.sharpSizes(for: acer).rows == [
            SharpSizeRow(size: Self.size(1280, 720), mode: nil, isCurrent: false),
            SharpSizeRow(size: Self.size(1600, 900), mode: acerMode, isCurrent: true),
            SharpSizeRow(size: Self.size(1920, 1080), mode: nil, isCurrent: false),
        ])
    }

    @Test func switchSetsPendingAndKeepClearsIt() throws {
        let mode1600 = Self.hiDPI(1600, 900)
        let mode1680 = Self.hiDPI(1680, 945)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: mode1600, modes: [mode1600, mode1680])
        let setup = try Setup(displays: [acer])

        setup.model.switchMode(acer, to: mode1680)

        #expect(setup.switcher.calls == [.init(displayID: acer.id, mode: mode1680)])
        #expect(setup.model.pendingSwitch == PendingSwitch(
            displayID: acer.id,
            displayName: acer.name,
            previous: mode1600,
            new: mode1680,
            deadline: setup.now.addingTimeInterval(AppModel.revertDelay)
        ))
        #expect(AppModel.revertDelay == 15)
        #expect(setup.model.displays.first { $0.id == acer.id }?.currentMode == mode1680)

        setup.model.keepSwitch()
        #expect(setup.model.pendingSwitch == nil)
        #expect(setup.switcher.calls.count == 1)
    }

    @Test func revertSwitchesBack() throws {
        let nativeOneX = Self.oneX(1920, 1080)
        let mode1600 = Self.hiDPI(1600, 900)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: nativeOneX, modes: [mode1600, nativeOneX])
        let setup = try Setup(displays: [acer])

        #expect(setup.model.sharpSizes(for: acer).rows.allSatisfy { !$0.isCurrent })
        setup.model.switchMode(acer, to: mode1600)
        #expect(setup.model.pendingSwitch?.previous == nativeOneX)

        setup.model.revertSwitch()
        #expect(setup.switcher.calls == [
            .init(displayID: acer.id, mode: mode1600),
            .init(displayID: acer.id, mode: nativeOneX),
        ])
        #expect(setup.model.pendingSwitch == nil)
        #expect(setup.model.displays.first { $0.id == acer.id }?.currentMode == nativeOneX)
    }

    @Test func revertIfStillIgnoresAStaleSwitch() throws {
        let mode1440 = Self.hiDPI(1440, 810)
        let mode1600 = Self.hiDPI(1600, 900)
        let mode1680 = Self.hiDPI(1680, 945)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: mode1600, modes: [mode1440, mode1600, mode1680])
        let setup = try Setup(displays: [acer])

        setup.model.switchMode(acer, to: mode1680)
        let first = try #require(setup.model.pendingSwitch)
        setup.model.keepSwitch()

        setup.model.revertSwitch(ifStill: first)
        #expect(setup.switcher.calls.count == 1)
        #expect(setup.model.pendingSwitch == nil)

        setup.now = setup.now.addingTimeInterval(1)
        let updatedAcer = try #require(setup.model.displays.first)
        setup.model.switchMode(updatedAcer, to: mode1440)
        let second = try #require(setup.model.pendingSwitch)

        setup.model.revertSwitch(ifStill: first)
        #expect(setup.switcher.calls.count == 2)
        #expect(setup.model.pendingSwitch == second)

        setup.model.revertSwitch(ifStill: second)
        #expect(setup.switcher.calls.count == 3)
        #expect(setup.switcher.calls.last == .init(displayID: acer.id, mode: mode1680))
        #expect(setup.model.pendingSwitch == nil)
    }

    @Test func failedSwitchShowsErrorAndChangesNothing() throws {
        let mode1600 = Self.hiDPI(1600, 900)
        let mode1680 = Self.hiDPI(1680, 945)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: mode1600, modes: [mode1600, mode1680])
        let secondAcer = Self.display(id: 9, name: "Acer", vendor: 0x472, product: 0xEAA,
                                      currentMode: mode1600, modes: [mode1600, mode1680])
        let setup = try Setup(displays: [acer, secondAcer])
        setup.switcher.error = DisplayModeError.failed(-1)

        setup.model.switchMode(acer, to: mode1680)
        #expect(setup.model.modeError(for: acer) == DisplayModeError.failed(-1).localizedDescription)
        #expect(setup.model.modeError(for: secondAcer) == nil)
        #expect(setup.model.pendingSwitch == nil)

        setup.switcher.error = nil
        setup.model.switchMode(acer, to: mode1680)
        #expect(setup.model.modeError(for: acer) == nil)
        #expect(setup.model.pendingSwitch?.new == mode1680)
    }

    @Test func failedRevertReportsSwitchBackError() throws {
        let mode1600 = Self.hiDPI(1600, 900)
        let mode1680 = Self.hiDPI(1680, 945)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: mode1600, modes: [mode1600, mode1680])
        let setup = try Setup(displays: [acer])

        setup.model.switchMode(acer, to: mode1680)
        setup.switcher.error = DisplayModeError.notAvailable
        setup.model.revertSwitch()

        #expect(setup.model.pendingSwitch == nil)
        #expect(setup.model.modeError(for: acer)
                == "Couldn't switch back: That size is no longer available on this display.")
    }

    @Test func revertForAMissingDisplayClearsQuietly() throws {
        let mode1600 = Self.hiDPI(1600, 900)
        let mode1680 = Self.hiDPI(1680, 945)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: mode1600, modes: [mode1600, mode1680])
        let setup = try Setup(displays: [Self.builtin, acer])

        setup.model.switchMode(acer, to: mode1680)
        #expect(setup.model.pendingSwitch != nil)

        setup.displays = [Self.builtin]
        setup.switcher.error = DisplayModeError.notAvailable
        setup.model.revertSwitch()

        #expect(setup.model.pendingSwitch == nil)
        #expect(setup.model.modeError(for: acer) == nil)
    }

    @Test func refreshClearsPendingSwitchWhenDisplayDisconnects() async throws {
        let mode1600 = Self.hiDPI(1600, 900)
        let mode1680 = Self.hiDPI(1680, 945)
        let dellMode = Self.hiDPI(2560, 1080)
        let acer = Self.display(id: 2, name: "PM161Q J", vendor: 0x472, product: 0xEAA,
                                currentMode: mode1600, modes: [mode1600, mode1680])
        let dell = Self.display(id: 3, name: "Dell", vendor: 0x10AC, product: 0xA132,
                                native: Self.size(3440, 1440), currentMode: dellMode, modes: [dellMode])
        let sleeper = FakeSleep(immediate: false)
        let setup = try Setup(displays: [Self.builtin, acer, dell], sleep: { try await sleeper.sleep($0) })

        setup.model.switchMode(acer, to: mode1680)
        await sleeper.waitUntilStarted()
        #expect(setup.model.pendingSwitch?.displayName == "PM161Q J")
        #expect(!setup.model.canSwitch(dell))

        setup.displays = [Self.builtin, dell]
        setup.model.refresh()
        await sleeper.waitUntilCancelled()

        #expect(setup.model.pendingSwitch == nil)
        #expect(setup.switcher.calls.count == 1)
        #expect(setup.model.modeError(for: acer) == nil)
        #expect(setup.model.canSwitch(dell))
        #expect(await sleeper.wasCancelled)
    }

    @Test func noSwitchingWhileMirroredOrPending() throws {
        let mode1600 = Self.hiDPI(1600, 900)
        let mode1680 = Self.hiDPI(1680, 945)
        let dellModeA = Self.hiDPI(2560, 1080)
        let dellModeB = Self.hiDPI(3072, 1286)
        let mirroredAcer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                        currentMode: mode1600, modes: [mode1600, mode1680], isMirrored: true)
        let dell = Self.display(id: 3, name: "Dell", vendor: 0x10AC, product: 0xA132,
                                native: Self.size(3440, 1440), currentMode: dellModeA,
                                modes: [dellModeA, dellModeB])
        let noCurrentMode = Self.display(id: 4, name: "NoMode", vendor: 0x1234, product: 0x5678,
                                         currentMode: nil, modes: [mode1600, mode1680])
        let setup = try Setup(displays: [mirroredAcer, dell, noCurrentMode])

        #expect(!setup.model.canSwitch(mirroredAcer))
        #expect(!setup.model.canSwitch(noCurrentMode))
        #expect(setup.model.canSwitch(dell))

        setup.model.switchMode(mirroredAcer, to: mode1680)
        #expect(setup.switcher.calls.isEmpty)
        #expect(setup.model.pendingSwitch == nil)

        setup.model.switchMode(dell, to: dellModeB)
        #expect(setup.model.pendingSwitch?.new == dellModeB)
        #expect(!setup.model.canSwitch(dell))

        setup.model.switchMode(dell, to: dellModeA)
        #expect(setup.switcher.calls.count == 1)
        #expect(setup.model.pendingSwitch?.new == dellModeB)
    }

    @Test func timeoutRevertsPendingSwitch() async throws {
        let mode1600 = Self.hiDPI(1600, 900)
        let mode1680 = Self.hiDPI(1680, 945)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: mode1600, modes: [mode1600, mode1680])
        let sleeper = FakeSleep(immediate: true)
        let setup = try Setup(displays: [acer], sleep: { try await sleeper.sleep($0) })

        await withCheckedContinuation { done in
            let original = setup.switcher.onSwitch
            setup.switcher.onSwitch = { id, mode in
                original?(id, mode)
                if setup.switcher.calls.count == 2 { done.resume() }
            }
            setup.model.switchMode(acer, to: mode1680)
        }

        #expect(await sleeper.delays == [AppModel.revertDelay])
        #expect(setup.switcher.calls == [
            .init(displayID: acer.id, mode: mode1680),
            .init(displayID: acer.id, mode: mode1600),
        ])
        #expect(setup.model.pendingSwitch == nil)
        #expect(setup.model.displays.first { $0.id == acer.id }?.currentMode == mode1600)
    }

    @Test func keepBeforeTimeoutCancelsRevertTask() async throws {
        let mode1600 = Self.hiDPI(1600, 900)
        let mode1680 = Self.hiDPI(1680, 945)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: mode1600, modes: [mode1600, mode1680])
        let sleeper = FakeSleep(immediate: false)
        let setup = try Setup(displays: [acer], sleep: { try await sleeper.sleep($0) })

        setup.model.switchMode(acer, to: mode1680)
        await sleeper.waitUntilStarted()

        setup.model.keepSwitch()
        await sleeper.waitUntilCancelled()

        #expect(await sleeper.wasCancelled)
        #expect(setup.model.pendingSwitch == nil)
        #expect(setup.switcher.calls == [.init(displayID: acer.id, mode: mode1680)])
        #expect(setup.model.displays.first { $0.id == acer.id }?.currentMode == mode1680)
    }

    @Test func appDelegateRevertsPendingSwitchOnTerminate() throws {
        let mode1600 = Self.hiDPI(1600, 900)
        let mode1680 = Self.hiDPI(1680, 945)
        let acer = Self.display(id: 2, name: "Acer", vendor: 0x472, product: 0xEAA,
                                currentMode: mode1600, modes: [mode1600, mode1680])
        let setup = try Setup(displays: [acer])
        let delegate = AppDelegate(model: setup.model)

        setup.model.switchMode(acer, to: mode1680)
        #expect(setup.model.pendingSwitch != nil)

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        #expect(setup.model.pendingSwitch == nil)
        #expect(setup.switcher.calls == [
            .init(displayID: acer.id, mode: mode1680),
            .init(displayID: acer.id, mode: mode1600),
        ])
    }
}
