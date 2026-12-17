import Foundation
import Observation

/// One display model's saved profile and the draft being edited, with the
/// size, default-size and Advanced choices the window offers. The draft starts
/// as exactly the saved profile (or the default one) and only the fields the
/// user changes are written. Profiles the window can't edit ignore every setter.
@MainActor @Observable
final class ProfileEditor {
    enum DefaultSize: Hashable {
        /// "Let macOS decide": no `targetDefaultPPMM`.
        case automatic
        case size(PixelSize)
        /// "Keep the current setting": a stored value that matches none of the sizes.
        case keep(Double)
    }

    let modelID: DisplayModelID
    private(set) var saved: DisplayProfile?
    private(set) var draft: DisplayProfile
    /// The installed override's entry pixel sizes; empty when no file is installed, nil when unreadable.
    private(set) var installedPixels: Set<PixelSize>?
    /// View state for revealing odd candidate rows in the checklist; not saved.
    var showsOddSizes = false
    private var display: Display
    /// What an unsaved model's draft starts as, and what it is compared with. Fixed at
    /// init: a refresh that detects the native size later replaces a clean editor instead.
    private let unsavedBase: DisplayProfile
    /// What the user typed in Custom sizes; nil when showing sizes derived from the draft.
    private var typedCustomSizesText: String?
    /// What the user typed in the native size field and hasn't committed yet.
    private var pendingNativeText: String?
    /// The size the user chose as the default, so edits that remove it can drop it.
    private var pickedDefaultSize: PixelSize?

    /// Without a saved profile and without a default profile (unknown native size),
    /// the draft holds only the IDs and name until a native size is entered.
    init(saved: DisplayProfile?, display: Display, installedPixels: Set<PixelSize>? = []) {
        modelID = display.modelID
        self.saved = saved
        self.installedPixels = installedPixels
        self.display = display
        unsavedBase = Self.unsavedBase(for: display)
        draft = saved ?? unsavedBase
        pickedDefaultSize = saved == nil ? draft.targetDefaultPPMM.flatMap(closestSize(toPPMM:)) : nil
    }

    private static func unsavedBase(for display: Display) -> DisplayProfile {
        DisplayProfile.defaultProfile(for: display)
            ?? DisplayProfile(name: display.name, vendorID: display.vendorID, productID: display.productID)
    }

    /// True when a profile started now would differ from what this editor's unsaved draft started
    /// as, because more is known about the display. Only matters while there is no saved profile.
    func hasOutdatedStart(for display: Display) -> Bool {
        saved == nil && unsavedBase != Self.unsavedBase(for: display)
    }

    /// Refreshes what's known about the display and installed override, leaving the draft and the user's picks alone.
    func update(display: Display, installedPixels: Set<PixelSize>?) {
        self.display = display
        self.installedPixels = installedPixels
    }

    /// Refreshes the installed override's entry pixel sizes, leaving the draft alone.
    func update(installedPixels: Set<PixelSize>?) {
        self.installedPixels = installedPixels
    }

    /// False for raw profiles and ones using `sizes.aspectRatio.of`, which only config.json can change.
    var isEditable: Bool {
        draft.raw == nil && draft.sizes?.aspectRatio?.of == nil
    }

    private var hasDraftEdits: Bool {
        Self.normalized(draft) != Self.normalized(saved ?? unsavedBase)
    }

    var isDirty: Bool {
        hasDraftEdits || pendingNativeText != nil || customSizesError != nil
    }

    /// Whether saving would change config.json: no saved profile yet, or the draft differs from it.
    var needsSave: Bool {
        saved == nil || hasDraftEdits
    }

    func discard() {
        draft = saved ?? unsavedBase
        typedCustomSizesText = nil
        pendingNativeText = nil
        pickedDefaultSize = saved == nil ? draft.targetDefaultPPMM.flatMap(closestSize(toPPMM:)) : nil
    }

    /// After the profile was saved (or removed, with nil). The draft stays as it is.
    func markSaved(_ profile: DisplayProfile?) {
        saved = profile
        if profile != nil { pickedDefaultSize = nil }
    }

    /// Why Install is disabled, nil when the draft can be installed.
    var blockingReason: String? {
        if let customSizesError { return customSizesError }
        if let pending = pendingNativeText {
            return PixelSize(pending) == nil ? "Enter the native size as WIDTHxHEIGHT."
                                             : "Press Return to use the native size you typed."
        }
        if blocksOnNativeSize { return "Enter the native size under Advanced." }
        do {
            _ = try draft.fileContents()
            return nil
        } catch ProfileError.noSizes {
            return "Choose at least one size."
        } catch {
            return error.localizedDescription
        }
    }

    /// A missing `variants` is the same as the default, and `evenOnly: false` is the same as absent,
    /// so neither counts as an edit.
    private static func normalized(_ profile: DisplayProfile) -> DisplayProfile {
        var profile = profile
        if profile.variants == DisplayProfile.defaultVariants { profile.variants = nil }
        if profile.sizes?.aspectRatio?.evenOnly == false { profile.sizes?.aspectRatio?.evenOnly = nil }
        return profile
    }

    // MARK: Sizes

    var resultingSizes: [PixelSize] {
        (try? draft.resolvedSizes()) ?? []
    }

    /// Candidate sharp sizes for this display, or empty rows while the native size is unknown.
    var checklist: SizeChecklist {
        guard let native = nativeSize else {
            return SizeChecklist(rows: [], hiddenRemovedOddCount: 0, hasOdd: false)
        }
        return SizeChecklist.make(
            native: native,
            checked: Set(resultingSizes),
            modes: display.modes,
            current: display.currentMode,
            installedPixels: installedPixels,
            backingLimit: display.backingLimit,
            showOdd: showsOddSizes
        )
    }

    /// Checks or unchecks one row, converting a range draft to a sorted list on the first change.
    /// No-op when the profile isn't editable or the row is locked.
    func setChecked(_ size: PixelSize, _ isChecked: Bool) {
        guard isEditable else { return }
        let locked = lockedSizes
        guard !locked.contains(size) else { return }
        var sizes = Set(resultingSizes).union(locked)
        let changed = isChecked ? sizes.insert(size).inserted : sizes.remove(size) != nil
        guard changed else { return }
        if customSizesError == nil { typedCustomSizesText = nil }
        setList(sizes)
    }

    /// Draft sizes outside the native grid (and not locked), or what the user typed in the field.
    /// Valid edits convert the draft to a sorted list of checked grid sizes, locked sizes and the typed sizes.
    var customSizesText: String {
        get { typedCustomSizesText ?? derivedCustomSizesText }
        set {
            guard isEditable else { return }
            typedCustomSizesText = newValue
            let parsed = Self.parseSizes(newValue)
            guard parsed.invalid.isEmpty else { return }
            let locked = lockedSizes
            let current = Set(resultingSizes).union(locked)
            let updated = Set(resultingSizes).intersection(gridSizes).union(locked).union(parsed.sizes)
            if updated != current { setList(updated) }
        }
    }

    var customSizesError: String? {
        guard let text = typedCustomSizesText else { return nil }
        let invalid = Self.parseSizes(text).invalid
        return invalid.isEmpty ? nil : "Not a size: \(invalid.joined(separator: ", "))"
    }

    /// Set when a size is too large to draw at 2× within the display's framebuffer limit.
    var oversizeWarning: String? {
        let limit = display.backingLimit
        guard resultingSizes.contains(where: { !$0.fitsHiDPI(within: limit) }) else { return nil }
        return display.maxBackingSize == nil
            ? "Larger than \(limit.displayText) at double resolution, the limit of base M1 and M2 Macs; may not appear on those."
            : "Larger than this Mac can draw sharp on this monitor (\(limit.displayText) at double resolution); macOS won't offer it."
    }

    /// The draft's native size, else the detected one.
    var nativeSize: PixelSize? {
        draft.nativeSize ?? display.nativeSize
    }

    private var ratioSource: PixelSize? {
        draft.sizes?.aspectRatio?.of ?? nativeSize
    }

    private var gridSizes: Set<PixelSize> {
        nativeSize.map { SizeChecklist.grid(for: $0, backingLimit: display.backingLimit) } ?? []
    }

    private var lockedSizes: Set<PixelSize> {
        Set(checklist.rows.filter(\.isLocked).map(\.size))
    }

    private var derivedCustomSizesText: String {
        let excluded = gridSizes.union(lockedSizes)
        return resultingSizes
            .filter { !excluded.contains($0) }
            .map(\.displayText)
            .joined(separator: ", ")
    }

    private static func parseSizes(_ text: String) -> (sizes: [PixelSize], invalid: [String]) {
        var result: (sizes: [PixelSize], invalid: [String]) = ([], [])
        for entry in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init) {
            if let size = PixelSize(entry) { result.sizes.append(size) } else { result.invalid.append(entry) }
        }
        return result
    }

    private func setList(_ sizes: Set<PixelSize>) {
        let sorted = sizes.sorted { ($0.width, $0.height) < ($1.width, $1.height) }
        editSizes {
            $0.aspectRatio = nil
            $0.extra = sorted.isEmpty ? nil : sorted
        }
    }

    private func editSizes(_ change: (inout DisplayProfile.Sizes) -> Void) {
        var sizes = draft.sizes ?? DisplayProfile.Sizes()
        change(&sizes)
        draft.sizes = sizes
        dropRemovedDefaultSize()
    }

    // MARK: Default size

    /// "Let macOS decide", each resulting size, and the loaded value when it matches none of them.
    var defaultSizeOptions: [DefaultSize] {
        var options = [DefaultSize.automatic] + resultingSizes.map(DefaultSize.size)
        if case .keep(let value) = defaultSize { options.append(.keep(value)) }
        return options
    }

    /// The stored value as the closest size within 0.5%, never rewritten by loading.
    /// Setting a size writes its `targetDefaultPPMM`; edits that remove a size the user picked reset it.
    var defaultSize: DefaultSize {
        get {
            guard let value = draft.targetDefaultPPMM else { return .automatic }
            return closestSize(toPPMM: value).map(DefaultSize.size) ?? .keep(value)
        }
        set {
            guard isEditable else { return }
            pickedDefaultSize = nil
            switch newValue {
            case .automatic: draft.targetDefaultPPMM = nil
            case .keep(let value): draft.targetDefaultPPMM = value
            case .size(let size):
                guard let value = ppmm(of: size) else { return }
                draft.targetDefaultPPMM = value
                pickedDefaultSize = size
            }
        }
    }

    /// Hidden when the physical width is unknown or the override has no 2x entries.
    var showsDefaultSize: Bool {
        display.physicalWidthMM != nil && variants.contains { $0.scale == 2 }
    }

    private func ppmm(of size: PixelSize) -> Double? {
        display.physicalWidthMM.map { DisplayProfile.targetPPMM(looksLikeWidth: size.width, physicalWidthMM: $0) }
    }

    private func closestSize(toPPMM value: Double) -> PixelSize? {
        guard value > 0 else { return nil }
        return resultingSizes
            .compactMap { size in ppmm(of: size).map { (size, abs($0 - value) / value) } }
            .filter { $0.1 <= 0.005 }
            .min { $0.1 < $1.1 }?.0
    }

    private func dropRemovedDefaultSize() {
        guard let picked = pickedDefaultSize, !resultingSizes.contains(picked) else { return }
        draft.targetDefaultPPMM = nil
        pickedDefaultSize = nil
    }

    // MARK: Advanced

    struct VariantOption: Hashable {
        let variant: DisplayOverride.Variant
        let caption: String

        var label: String { variant.label }
    }

    /// The entry types the window offers as checkboxes, in display order.
    static let variantOptions: [VariantOption] = [
        VariantOption(
            variant: DisplayOverride.Variant(scale: 2, flags: []),
            caption: "Draws each size at double resolution and scales it to the panel. This is the HiDPI mode."
        ),
        VariantOption(
            variant: DisplayOverride.Variant(scale: 1, flags: []),
            caption: "Also offers each size drawn at its own resolution: blurrier, lighter on the GPU."
        ),
        VariantOption(
            variant: DisplayOverride.Variant(scale: 2, flags: [0x9, 0x200000]),
            caption: "Written by some other display tools. What these flags change hasn't been verified."
        ),
    ]

    private static let knownVariants = Set(variantOptions.map(\.variant))

    /// True when the editor has no native size to build the checklist from.
    var needsNativeSize: Bool {
        isEditable && ratioSource == nil
    }

    /// True when the draft itself can't generate an override without a native size.
    private var blocksOnNativeSize: Bool {
        needsNativeSize && (draft.sizes == nil || draft.sizes?.aspectRatio != nil)
    }

    /// What the native size field shows: what was typed until `commitNativeSize`, else the
    /// draft's native size, else the detected one. Typing changes nothing in the draft.
    var nativeSizeText: String {
        get { pendingNativeText ?? committedNativeText }
        set {
            guard isEditable else { return }
            pendingNativeText = newValue == committedNativeText ? nil : newValue
        }
    }

    private var committedNativeText: String {
        nativeSize?.description ?? ""
    }

    /// Writes the typed native size to the draft if it is a size; otherwise `nativeSizeError` says so.
    func commitNativeSize() {
        guard let size = pendingNativeText.flatMap(PixelSize.init) else { return }
        setNativeSize(size)
    }

    var nativeSizeError: String? {
        guard let pending = pendingNativeText, PixelSize(pending) == nil else { return nil }
        return "Enter the size as WIDTHxHEIGHT, like 1920x1080."
    }

    var canResetNativeSize: Bool {
        display.nativeSize != nil
    }

    func resetNativeSize() {
        guard let detected = display.nativeSize, isEditable else { return }
        setNativeSize(detected)
    }

    /// A draft without sizes (unknown native size) gets the default profile's for the new native size.
    private func setNativeSize(_ size: PixelSize) {
        pendingNativeText = nil
        draft.nativeSize = size
        if draft.sizes == nil, draft.raw == nil,
           let seed = DisplayProfile.defaultProfile(for: display, nativeSize: size) {
            draft.sizes = seed.sizes
            draft.targetDefaultPPMM = seed.targetDefaultPPMM
            pickedDefaultSize = seed.targetDefaultPPMM.flatMap(closestSize(toPPMM:))
        }
        if customSizesError == nil { typedCustomSizesText = nil }
        dropRemovedDefaultSize()
    }

    var variants: [DisplayOverride.Variant] {
        draft.variants ?? DisplayProfile.defaultVariants
    }

    /// Variants in the draft that aren't one of the window's checkboxes (e.g., legacy flag words).
    var otherVariants: [DisplayOverride.Variant] {
        variants.filter { !Self.knownVariants.contains($0) }
    }

    func hasVariant(_ variant: DisplayOverride.Variant) -> Bool {
        variants.contains(variant)
    }

    /// False only when `variant` is the sole entry left (variants can't be empty).
    func canToggleVariant(_ variant: DisplayOverride.Variant) -> Bool {
        !hasVariant(variant) || variants.contains { $0 != variant }
    }

    /// Appends `variant` when `included` is true (if absent), or removes it when false
    /// while leaving at least one variant.
    func setVariant(_ variant: DisplayOverride.Variant, included: Bool) {
        guard isEditable else { return }
        if included {
            guard !variants.contains(variant) else { return }
            editVariants { $0.append(variant) }
        } else {
            guard variants.contains(variant), variants.contains(where: { $0 != variant }) else { return }
            editVariants { $0.removeAll { $0 == variant } }
        }
    }

    private func editVariants(_ change: (inout [DisplayOverride.Variant]) -> Void) {
        guard isEditable else { return }
        var variants = variants
        change(&variants)
        draft.variants = variants
    }
}
