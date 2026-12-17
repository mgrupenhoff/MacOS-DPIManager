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
    private var display: Display
    /// What an unsaved model's draft starts as, and what it is compared with. Fixed at
    /// init: a refresh that detects the native size later replaces a clean editor instead.
    private let unsavedBase: DisplayProfile
    private var extraText: String
    /// What the user typed in the native size field and hasn't committed yet.
    private var pendingNativeText: String?
    /// The size the user chose as the default, so edits that remove it can drop it.
    private var pickedDefaultSize: PixelSize?

    /// Without a saved profile and without a default profile (unknown native size),
    /// the draft holds only the IDs and name until a native size is entered.
    init(saved: DisplayProfile?, display: Display) {
        modelID = display.modelID
        self.saved = saved
        self.display = display
        unsavedBase = Self.unsavedBase(for: display)
        draft = saved ?? unsavedBase
        extraText = Self.extraText(of: saved ?? unsavedBase)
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

    /// Refreshes what's known about the display, leaving the draft and the user's picks alone.
    func update(display: Display) {
        self.display = display
    }

    /// False for raw profiles and ones using `sizes.aspectRatio.of`, which only config.json can change.
    var isEditable: Bool {
        draft.raw == nil && draft.sizes?.aspectRatio?.of == nil
    }

    private var hasDraftEdits: Bool {
        Self.normalized(draft) != Self.normalized(saved ?? unsavedBase)
    }

    var isDirty: Bool {
        hasDraftEdits || pendingNativeText != nil || extraSizesError != nil
    }

    /// Whether saving would change config.json: no saved profile yet, or the draft differs from it.
    var needsSave: Bool {
        saved == nil || hasDraftEdits
    }

    func discard() {
        draft = saved ?? unsavedBase
        extraText = Self.extraText(of: draft)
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
        if let extraSizesError { return extraSizesError }
        if let pending = pendingNativeText {
            return PixelSize(pending) == nil ? "Enter the native size as WIDTHxHEIGHT."
                                             : "Press Return to use the native size you typed."
        }
        if needsNativeSize { return "Enter the native size under Advanced." }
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

    /// The exact-ratio sizes from half the native width up to what the 2x backing
    /// store allows, filtered to even sizes when `evenOnly` is set, else aligned to
    /// the current range's stride phase (or the top when there is no active range) so
    /// every pick resolves to itself and keeps the largest size. Matching-ratio
    /// endpoints from the draft or saved profile that pass the same filter are included too.
    var candidateSizes: [PixelSize] {
        guard let source = ratioSource else { return [] }
        let ratio = source.reducedRatio
        let top = min(source.width, DisplayProfile.maxBackingWidth / 2)
        let include: (PixelSize) -> Bool
        if draft.sizes?.aspectRatio?.evenOnly == true {
            let native = nativeSize ?? source
            include = { $0.scalesEvenly(on: native) }
        } else {
            let step = max(draft.sizes?.aspectRatio?.step ?? 1, 1)
            let anchor = (try? draft.rangeSizes())?.first.map { $0.width / ratio.width } ?? (top / ratio.width)
            include = { ($0.width / ratio.width) % step == anchor % step }
        }
        let grid = PixelSize.aspectRatioSizes(of: source, minWidth: source.width / 2, maxWidth: top)
            .filter(include)
        let endpoints = [draft, saved]
            .compactMap { try? $0?.rangeSizes() }
            .flatMap { [$0.first, $0.last].compactMap { $0 } }
            .filter { $0.reducedRatio == ratio && include($0) }
        return Set(grid + endpoints).sorted { ($0.width, $0.height) < ($1.width, $1.height) }
    }

    /// True when the range includes sizes that don't scale evenly (the default; `evenOnly` off).
    /// Unchecking sets `evenOnly`, snaps the endpoints to even candidates, and writes a detected
    /// native size to the draft if missing so CLI and window agree.
    var includeUnevenSizes: Bool {
        get { draft.sizes?.aspectRatio?.evenOnly != true }
        set {
            guard isEditable, draft.sizes?.aspectRatio != nil else { return }
            let wantEvenOnly = !newValue
            guard (draft.sizes?.aspectRatio?.evenOnly == true) != wantEvenOnly else { return }
            if wantEvenOnly {
                enableEvenOnly()
            } else {
                editSizes { $0.aspectRatio?.evenOnly = nil }
            }
        }
    }

    /// Hidden when the pickers are hidden or the draft has no range to filter.
    var showsIncludeUnevenSizes: Bool {
        !candidateSizes.isEmpty && draft.sizes?.aspectRatio != nil
    }

    /// The first size of the range. Setting it writes `minWidth`, and moves the largest if it would be smaller.
    var smallest: PixelSize? {
        get { (try? draft.rangeSizes())?.first }
        set {
            guard let width = newValue?.width else { return }
            editRange(seed: width) { range in
                range.minWidth = width
                if let currentMax = range.maxWidth ?? ratioSource?.width, width > currentMax {
                    range.maxWidth = width
                }
            }
        }
    }

    /// The last size of the range. Setting it writes `maxWidth`, and moves the smallest if it would be larger.
    var largest: PixelSize? {
        get { (try? draft.rangeSizes())?.last }
        set {
            guard let width = newValue?.width else { return }
            editRange(seed: width) { range in
                range.maxWidth = width
                range.minWidth = min(range.minWidth, width)
            }
        }
    }

    /// The extra sizes as typed. They're written to the draft only while every entry is a size.
    var extraSizesText: String {
        get { extraText }
        set {
            guard isEditable else { return }
            extraText = newValue
            let parsed = parsedExtras
            guard parsed.invalid.isEmpty else { return }
            let extra = parsed.sizes.isEmpty ? nil : parsed.sizes
            if extra != draft.sizes?.extra { editSizes { $0.extra = extra } }
        }
    }

    var extraSizesError: String? {
        let invalid = parsedExtras.invalid
        return invalid.isEmpty ? nil : "Not a size: \(invalid.joined(separator: ", "))"
    }

    var wideSizeWarning: String? {
        resultingSizes.contains { 2 * $0.width > DisplayProfile.maxBackingWidth }
            ? "Wider than the \(DisplayProfile.maxBackingWidth)-pixel HiDPI limit of base M1 and M2 Macs; may not appear on those."
            : nil
    }

    /// The draft's native size, else the detected one.
    var nativeSize: PixelSize? {
        draft.nativeSize ?? display.nativeSize
    }

    private var ratioSource: PixelSize? {
        draft.sizes?.aspectRatio?.of ?? nativeSize
    }

    private var parsedExtras: (sizes: [PixelSize], invalid: [String]) {
        var result: (sizes: [PixelSize], invalid: [String]) = ([], [])
        for entry in extraText.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init) {
            if let size = PixelSize(entry) { result.sizes.append(size) } else { result.invalid.append(entry) }
        }
        return result
    }

    private static func extraText(of profile: DisplayProfile) -> String {
        profile.sizes?.extra?.map(\.displayText).joined(separator: ", ") ?? ""
    }

    /// A range that doesn't exist yet (or currently yields no sizes) starts at `seed` on both ends.
    private func editRange(seed: UInt32, _ change: (inout DisplayProfile.AspectRatioRange) -> Void) {
        guard isEditable else { return }
        var range = draft.sizes?.aspectRatio ?? .init(minWidth: seed, maxWidth: seed)
        if (try? draft.rangeSizes())?.isEmpty != false {
            range.minWidth = seed
            range.maxWidth = seed
            if range.step == 0 { range.step = 1 }
        } else {
            change(&range)
        }
        editSizes { $0.aspectRatio = range }
    }

    private func enableEvenOnly() {
        if draft.nativeSize == nil, let detected = display.nativeSize {
            draft.nativeSize = detected
        }
        let oldSmallest = smallest
        let oldLargest = largest
        draft.sizes?.aspectRatio?.evenOnly = true
        if let oldSmallest, let oldLargest,
           let snapped = Self.snappedEvenBounds(oldSmallest: oldSmallest, oldLargest: oldLargest,
                                                candidates: candidateSizes) {
            draft.sizes?.aspectRatio?.minWidth = snapped.min.width
            if draft.sizes?.aspectRatio?.maxWidth != nil || snapped.max != oldLargest {
                draft.sizes?.aspectRatio?.maxWidth = snapped.max.width
            }
        }
        dropRemovedDefaultSize()
    }

    /// Smallest candidate ≥ `oldSmallest` and largest ≤ `oldLargest`; if none fall in between,
    /// the candidate nearest `oldSmallest` for both ends.
    private static func snappedEvenBounds(oldSmallest: PixelSize, oldLargest: PixelSize,
                                          candidates: [PixelSize]) -> (min: PixelSize, max: PixelSize)? {
        if let smallest = candidates.first(where: { $0.width >= oldSmallest.width }),
           let largest = candidates.last(where: { $0.width <= oldLargest.width }),
           smallest.width <= largest.width {
            return (smallest, largest)
        }
        guard let nearest = candidates.min(by: {
            abs(Int($0.width) - Int(oldSmallest.width)) < abs(Int($1.width) - Int(oldSmallest.width))
        }) else { return nil }
        return (nearest, nearest)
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

    /// True when the draft generates sizes from a native size that nobody knows.
    var needsNativeSize: Bool {
        isEditable && ratioSource == nil && (draft.sizes == nil || draft.sizes?.aspectRatio != nil)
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
