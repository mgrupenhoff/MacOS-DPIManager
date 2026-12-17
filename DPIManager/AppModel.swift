import CoreGraphics
import Foundation
import Observation

/// A display mode switch waiting for confirmation before `deadline`.
struct PendingSwitch: Equatable {
    let displayID: CGDirectDisplayID
    let displayName: String
    let previous: DisplayMode
    let new: DisplayMode
    let deadline: Date
}

/// Everything the window shows and does, without any view: the connected displays and the
/// selection, config.json, one `ProfileEditor` per monitor model, each model's saved status,
/// mode switching with revert, and the install, save and remove flows. Tests replace what it
/// reads from and changes on this Mac through `Environment`.
@MainActor @Observable
final class AppModel {
    static let revertDelay: TimeInterval = 15

    struct Environment {
        var configURL = ProfileConfig.defaultURL
        var root = DisplayOverride.overridesRoot
        var displays: @MainActor () -> [Display] = DisplayManager.connectedDisplays
        var displayResolutionEnabled: () -> Bool? = { WindowServerPreferences.displayResolutionEnabled() }
        /// Runs the plan as root off the main actor and returns the lines the executor logged.
        var runner: @Sendable (InstallPlan) async throws -> [String] = { plan in
            try await Task.detached { try PrivilegedRunner.run(plan) }.value
        }
        var setMode: @MainActor (CGDirectDisplayID, DisplayMode) throws -> Void = DisplayManager.setMode
        var now: () -> Date = Date.init
        var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    }

    /// How a model's saved profile compares with its installed override file.
    enum SavedStatus: Equatable { case notInstalled, current, differs, unmanaged, error(String) }

    /// `upToDate` is a disabled button that needs no explanation: the preview already says so.
    enum PrimaryAction: Equatable { case install, saveProfile, upToDate, disabled(String) }

    private let environment: Environment
    private var config = ProfileConfig(displays: [])
    private var editors: [DisplayModelID: ProfileEditor] = [:]
    private var statuses: [DisplayModelID: SavedStatus] = [:]

    private(set) var displays: [Display] = []
    /// The display whose profile the window shows. Setting it records the user's choice, so a monitor
    /// that is unplugged and plugged back in is selected again.
    var selectedID: CGDirectDisplayID? {
        get { selection }
        set {
            selection = newValue
            chosenModelID = displays.first { $0.id == newValue }?.modelID
        }
    }
    private var selection: CGDirectDisplayID?
    /// The model of the display the user last chose; nil until they choose one.
    private var chosenModelID: DisplayModelID?
    /// Why config.json couldn't be loaded. While set, nothing is installed or saved.
    private(set) var configError: String?
    /// The model whose install or remove plan is currently running.
    private var inFlightModelID: DisplayModelID?
    /// True while the runner is working.
    var isBusy: Bool { inFlightModelID != nil }
    /// What the last successful install changed, for the sheet that tells what to do next.
    /// Held here, not in a view, so it survives the display going away; the sheet clears it.
    var lastInstall: PlanResult?
    /// "Canceled." or the error of a model's last action; gone when its next action starts.
    private var errors: [DisplayModelID: String] = [:]
    /// The display mode switch waiting to be kept or reverted.
    private(set) var pendingSwitch: PendingSwitch?
    /// The countdown task that reverts `pendingSwitch` if the user doesn't keep it in time.
    @ObservationIgnored nonisolated(unsafe) private var revertTask: Task<Void, Never>?
    /// The error of a display's last mode switch; gone when its next switch starts.
    private var modeErrors: [CGDirectDisplayID: String] = [:]
    /// Models installed this session that haven't been disconnected since. macOS reads an
    /// override only when the monitor connects, so their new sizes aren't offered yet.
    private var awaitingReplug: Set<DisplayModelID> = []

    init(environment: Environment = Environment()) {
        self.environment = environment
    }

    deinit {
        revertTask?.cancel()
    }

    // MARK: Displays and editors

    /// Reloads the displays and config.json and reconciles the editors with them. Drafts are
    /// kept, also for models that went away, and also while config.json doesn't load.
    func refresh() {
        displays = environment.displays()
        awaitingReplug.formIntersection(displays.map(\.modelID))
        if let pending = pendingSwitch, !displays.contains(where: { $0.id == pending.displayID }) {
            clearPendingSwitch()
        }
        loadConfig()
        Self.canonicalDisplays(from: displays).forEach(reconcileEditor(for:))
        refreshStatuses()
        reconcileSelection()
    }

    /// A display of the user's chosen model while one is connected; otherwise the first external display.
    private func reconcileSelection() {
        if let chosen = chosenModelID, let display = displays.first(where: { $0.modelID == chosen }) {
            if selectedDisplay?.modelID != chosen { selection = display.id }
        } else {
            selection = (displays.first { !$0.isBuiltin } ?? displays.first)?.id
        }
    }

    /// Nil for built-in displays. Displays of one model share an editor.
    func editor(for display: Display) -> ProfileEditor? {
        editors[display.modelID]
    }

    var selectedDisplay: Display? {
        displays.first { $0.id == selectedID }
    }

    /// True when another connected display is of the same model, so they share one profile.
    func sharesModel(_ display: Display) -> Bool {
        displays.filter { $0.modelID == display.modelID }.count > 1
    }

    // MARK: Sharp sizes and switching

    /// Sharp desktop modes offered for `display`, plus disabled rows for sizes its installed
    /// override asks for that macOS doesn't offer.
    func sharpSizes(for display: Display, includeOdd: Bool = false) -> SharpSizes {
        SharpSizes.rows(
            modes: display.modes,
            current: display.currentMode,
            installedSizes: display.isBuiltin ? [] : installedSharpSizes(for: display),
            nativeSize: display.nativeSize,
            includeOdd: includeOdd
        )
    }

    /// The sharp sizes the installed override asks for: half of each entry wider than the panel,
    /// which can only be a 2x entry. Narrower entries may be 1x sizes, whose halves macOS needn't
    /// offer, so they're left out rather than shown as missing.
    private func installedSharpSizes(for display: Display) -> [PixelSize] {
        guard let native = display.nativeSize,
              let pixels = editors[display.modelID]?.installedPixels else { return [] }
        return pixels.filter { $0.width > native.width }.compactMap(\.halved)
    }

    /// True after an install until the monitor is unplugged: macOS hasn't loaded the new override yet.
    func isAwaitingReplug(_ display: Display) -> Bool {
        awaitingReplug.contains(display.modelID)
    }

    /// True when `display` isn't mirrored, has a current mode, and no switch is waiting for confirmation.
    func canSwitch(_ display: Display) -> Bool {
        !display.isMirrored && display.currentMode != nil && pendingSwitch == nil
    }

    /// The last mode-switch error for this display, if any; cleared by its next switch.
    func modeError(for display: Display) -> String? {
        modeErrors[display.id]
    }

    /// Switches `display` to `mode` and starts the revert countdown against its previous mode.
    func switchMode(_ display: Display, to mode: DisplayMode) {
        guard canSwitch(display), let previous = display.currentMode, !previous.isSameMode(as: mode) else { return }
        modeErrors[display.id] = nil
        do {
            try environment.setMode(display.id, mode)
        } catch {
            modeErrors[display.id] = error.localizedDescription
            return
        }
        let pending = PendingSwitch(
            displayID: display.id,
            displayName: display.name,
            previous: previous,
            new: mode,
            deadline: environment.now().addingTimeInterval(Self.revertDelay)
        )
        pendingSwitch = pending
        revertTask?.cancel()
        let sleep = environment.sleep
        revertTask = Task { [weak self] in
            do {
                try await sleep(Self.revertDelay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.revertSwitch(ifStill: pending)
        }
        refresh()
    }

    /// Confirms the pending switch without changing the display mode again.
    func keepSwitch() {
        clearPendingSwitch()
    }

    /// Switches back to the mode from before the pending switch and clears it.
    /// If the display is no longer connected, clears quietly without leaving an error.
    func revertSwitch() {
        guard let pending = pendingSwitch else { return }
        clearPendingSwitch()
        modeErrors[pending.displayID] = nil
        var revertError: Error?
        do {
            try environment.setMode(pending.displayID, pending.previous)
        } catch {
            revertError = error
        }
        refresh()
        if let revertError, displays.contains(where: { $0.id == pending.displayID }) {
            modeErrors[pending.displayID] = "Couldn't switch back: \(revertError.localizedDescription)"
        }
    }

    /// Reverts only if `expected` is still the active pending switch, ignoring stale timers.
    func revertSwitch(ifStill expected: PendingSwitch) {
        guard pendingSwitch == expected else { return }
        revertSwitch()
    }

    private func clearPendingSwitch() {
        revertTask?.cancel()
        revertTask = nil
        pendingSwitch = nil
    }

    private func loadConfig() {
        do {
            config = try ProfileConfig.load(from: environment.configURL)
            configError = nil
        } catch {
            configError = error.localizedDescription
        }
    }

    /// One external display per model, preferring a detected native size, then a HiDPI current mode.
    private static func canonicalDisplays(from displays: [Display]) -> [Display] {
        func rank(_ display: Display) -> (Int, Int) {
            (display.nativeSize != nil ? 1 : 0, display.currentMode?.isHiDPI == true ? 1 : 0)
        }
        var chosen: [DisplayModelID: Display] = [:]
        var order: [DisplayModelID] = []
        for display in displays where !display.isBuiltin {
            if let existing = chosen[display.modelID] {
                if rank(display) > rank(existing) { chosen[display.modelID] = display }
            } else {
                chosen[display.modelID] = display
                order.append(display.modelID)
            }
        }
        return order.compactMap { chosen[$0] }
    }

    private func reconcileEditor(for display: Display) {
        let saved = config.profile(vendorID: display.vendorID, productID: display.productID)
        let installed = installedPixels(for: display.modelID)
        guard let editor = editors[display.modelID] else {
            editors[display.modelID] = ProfileEditor(saved: saved, display: display, installedPixels: installed)
            return
        }
        if inFlightModelID == display.modelID {
            editor.update(display: display, installedPixels: installed)
            return
        }
        let isOutdated = editor.saved != saved || editor.hasOutdatedStart(for: display)
        if isOutdated && !editor.isDirty {
            editors[display.modelID] = ProfileEditor(saved: saved, display: display, installedPixels: installed)
            return
        }
        if editor.saved != saved { editor.markSaved(saved) }
        editor.update(display: display, installedPixels: installed)
    }

    /// The entry pixel sizes in `modelID`'s installed override file: empty when no file is installed,
    /// nil when the file can't be read or parsed.
    private func installedPixels(for modelID: DisplayModelID) -> Set<PixelSize>? {
        let file = DisplayOverride.fileURL(for: modelID, root: environment.root)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? DisplayOverride.entryPixelSizes(inFile: data)
    }

    // MARK: Status, preview and actions

    func savedStatus(for display: Display) -> SavedStatus {
        statuses[display.modelID] ?? .notInstalled
    }

    /// Nil when config.json failed to load or the draft itself is invalid; returns a fallback
    /// summary when the installed override file can't be read or parsed.
    func preview(for editor: ProfileEditor) -> OverridePreview? {
        guard configError == nil else { return nil }
        let hiDPI = environment.displayResolutionEnabled()
        do {
            return try OverridePreview.make(draft: editor.draft, nativeSize: editor.nativeSize,
                                            root: environment.root, displayResolutionEnabled: hiDPI)
        } catch is ProfileError {
            return nil
        } catch {
            return OverridePreview.unreadableInstalledFile(displayResolutionEnabled: hiDPI)
        }
    }

    /// What the editor's main button does. Install, save and remove all check their own rules here
    /// or in `unavailableReason`.
    func primaryAction(for editor: ProfileEditor) -> PrimaryAction {
        if let reason = unavailableReason { return .disabled(reason) }
        if let reason = editor.blockingReason { return .disabled(reason) }
        do {
            if !(try installPlan(for: editor.draft)).isEmpty { return .install }
        } catch {
            return .disabled(error.localizedDescription)
        }
        return editor.needsSave ? .saveProfile : .upToDate
    }

    /// The error of the model's last action, if it failed or was canceled.
    func error(for editor: ProfileEditor) -> String? {
        errors[editor.modelID]
    }

    /// Whether Remove can run: something is installed for the model (even a file that can't be
    /// read), config.json loads and the runner is idle.
    func canRemove(_ editor: ProfileEditor) -> Bool {
        let file = DisplayOverride.fileURL(for: editor.modelID, root: environment.root)
        return unavailableReason == nil && FileManager.default.fileExists(atPath: file.path)
    }

    /// Why no action can run at all: config.json doesn't load, or the runner is working.
    private var unavailableReason: String? {
        if configError != nil { return "Fix config.json, then refresh." }
        return isBusy ? "Working…" : nil
    }

    private func installPlan(for profile: DisplayProfile) throws -> InstallPlan {
        try InstallPlan.install([profile], root: environment.root,
                                displayResolutionEnabled: environment.displayResolutionEnabled())
    }

    private func refreshStatuses() {
        statuses = editors.mapValues { configError == nil
            ? Self.status(of: $0.saved, modelID: $0.modelID, root: environment.root)
            : .error("config.json doesn't load")
        }
    }

    /// Compares the saved profile (never the draft) with the file; one model's error stays its own.
    private static func status(of saved: DisplayProfile?, modelID: DisplayModelID, root: URL) -> SavedStatus {
        guard let saved else {
            let file = DisplayOverride.fileURL(for: modelID, root: root)
            return FileManager.default.fileExists(atPath: file.path) ? .unmanaged : .notInstalled
        }
        do {
            _ = try saved.fileContents()
            let status = try OverrideStatus.check(saved, root: root)
            switch status.state {
            case .missing: return .notInstalled
            case .identical: return .current
            case .different: return .differs
            case .unreadable: return .error(status.changes.first ?? "The installed file can't be read.")
            }
        } catch {
            return .error(error.localizedDescription)
        }
    }

    // MARK: Install, save and remove

    /// Installs the draft, then saves it as the model's profile. On success `lastInstall` holds the
    /// result, even if only the save failed; otherwise `error(for:)` says why nothing was installed.
    func install(_ editor: ProfileEditor) async {
        guard primaryAction(for: editor) == .install else { return }
        beginAction(for: editor)
        let profile = editor.draft
        let plan: InstallPlan
        do {
            plan = try installPlan(for: profile)
        } catch {
            errors[editor.modelID] = error.localizedDescription
            return
        }
        guard let result = await run(plan, for: editor) else { return }
        lastInstall = result
        awaitingReplug.insert(editor.modelID)
        persist(profile, for: editor, failure: "The override was installed, but config.json couldn't be saved: ")
    }

    /// Saves the draft as the model's profile without installing anything.
    func saveProfile(_ editor: ProfileEditor) {
        guard primaryAction(for: editor) == .saveProfile else { return }
        beginAction(for: editor)
        persist(editor.draft, for: editor, failure: "config.json couldn't be saved: ")
    }

    /// Removes the installed override, then the saved profile. The draft stays.
    func remove(_ editor: ProfileEditor) async {
        guard canRemove(editor) else { return }
        beginAction(for: editor)
        let plan = InstallPlan(actions: [.remove(vendorID: editor.modelID.vendorID, productID: editor.modelID.productID)])
        guard await run(plan, for: editor) != nil else { return }
        persist(nil, for: editor, failure: "The override was removed, but config.json couldn't be updated: ")
    }

    /// Forgets the model's last error and the previous install's result.
    private func beginAction(for editor: ProfileEditor) {
        errors[editor.modelID] = nil
        lastInstall = nil
    }

    /// Runs the plan while `isBusy`, then refreshes the statuses (the files may have changed even
    /// when it failed). Nil, with the model's error set, when it was canceled or failed.
    private func run(_ plan: InstallPlan, for editor: ProfileEditor) async -> PlanResult? {
        inFlightModelID = editor.modelID
        defer {
            inFlightModelID = nil
            editor.update(installedPixels: installedPixels(for: editor.modelID))
            refreshStatuses()
        }
        do {
            return PlanResult(log: try await environment.runner(plan))
        } catch PrivilegedRunnerError.canceled {
            errors[editor.modelID] = "Canceled."
        } catch {
            errors[editor.modelID] = error.localizedDescription
        }
        return nil
    }

    /// Writes `profile` (nil removes it) to config.json and tells the editor, then updates the
    /// statuses. A failure sets the model's error to `failure` plus the reason.
    private func persist(_ profile: DisplayProfile?, for editor: ProfileEditor, failure: String) {
        do {
            try updateConfig(editor.modelID, to: profile)
            editor.markSaved(profile)
        } catch {
            errors[editor.modelID] = failure + error.localizedDescription
        }
        refreshStatuses()
    }

    /// Reloads config.json, replaces, adds or deletes one model's profile, and saves. It writes
    /// nothing when the file already holds the result, and nothing when it doesn't load.
    private func updateConfig(_ modelID: DisplayModelID, to profile: DisplayProfile?) throws {
        let current: ProfileConfig
        do {
            current = try ProfileConfig.load(from: environment.configURL)
        } catch {
            configError = error.localizedDescription
            throw error
        }
        var updated = current
        let index = updated.displays.firstIndex { $0.modelID == modelID }
        switch (index, profile) {
        case let (index?, profile?): updated.displays[index] = profile
        case let (index?, nil): updated.displays.remove(at: index)
        case let (nil, profile?): updated.displays.append(profile)
        case (nil, nil): break
        }
        if updated != current {
            try updated.save(to: environment.configURL)
        }
        config = updated
    }
}
