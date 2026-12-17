import Foundation
import Testing
@testable import DPIManager

@MainActor
struct ProfileEditorTests {
    private nonisolated static func size(_ width: UInt32, _ height: UInt32) -> PixelSize {
        PixelSize(width: width, height: height)
    }

    private static func display(name: String = "Acer", vendor: UInt32 = 0x472, product: UInt32 = 0xEAA,
                                native: PixelSize? = size(1920, 1080), current: DisplayMode? = nil,
                                widthMM: Double? = 344, modes: [DisplayMode] = []) -> Display {
        Display(id: vendor, vendorID: vendor, productID: product, name: name,
                nativeSize: native, isBuiltin: false, isMain: false,
                currentMode: current, physicalWidthMM: widthMM, modes: modes)
    }

    private static func hiDPI(_ width: UInt32, _ height: UInt32, rate: Double = 60, usable: Bool = true) -> DisplayMode {
        DisplayMode(pointSize: size(width, height),
                    pixelSize: size(width * 2, height * 2),
                    refreshRate: rate,
                    isUsableForDesktop: usable)
    }

    private static var dell: Display {
        display(name: "Dell", vendor: 0x10AC, product: 0xA132, native: size(3440, 1440), widthMM: 799)
    }

    private static func fixtureProfile(vendorID: UInt32, productID: UInt32) throws -> DisplayProfile {
        try #require(ProfileConfig.load(from: Fixtures.url("config.json")).profile(vendorID: vendorID, productID: productID))
    }

    private static func json(_ profile: DisplayProfile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(profile)
    }

    @Test func newDisplayStartsFromTheDefaultProfile() throws {
        let acer = Self.display()
        let editor = ProfileEditor(saved: nil, display: acer)
        #expect(editor.draft == DisplayProfile.defaultProfile(for: acer))
        #expect(!editor.isDirty && editor.isEditable && editor.blockingReason == nil)
        #expect(editor.modelID == DisplayModelID(vendorID: 0x472, productID: 0xEAA))
    }

    @Test func newProfileStaysARangeUntilChanged() {
        let acer = Self.display(modes: [Self.hiDPI(960, 540)])
        let editor = ProfileEditor(saved: nil, display: acer, installedPixels: [])
        #expect(editor.draft.sizes?.aspectRatio != nil)
        #expect(!editor.isDirty)
        let checkedSizes = editor.checklist.rows.filter(\.isChecked).map(\.size)
        #expect(checkedSizes == [
            Self.size(960, 540),
            Self.size(1280, 720),
            Self.size(1440, 810),
            Self.size(1600, 900),
            Self.size(1680, 945),
            Self.size(1920, 1080),
        ])
    }

    @Test func firstCheckConvertsToSortedList() {
        let acer = Self.display(modes: [Self.hiDPI(960, 540)])
        let editor = ProfileEditor(saved: nil, display: acer, installedPixels: [])
        editor.setChecked(Self.size(1200, 675), true)
        #expect(editor.draft.sizes?.aspectRatio == nil)
        #expect(editor.draft.sizes?.extra == [
            Self.size(960, 540),
            Self.size(1200, 675),
            Self.size(1280, 720),
            Self.size(1440, 810),
            Self.size(1600, 900),
            Self.size(1680, 945),
            Self.size(1920, 1080),
        ])
        #expect(editor.isDirty)
    }

    @Test func lockedRowsCannotBeUnchecked() {
        let acer = Self.display(modes: [Self.hiDPI(960, 540)])
        let editor = ProfileEditor(saved: nil, display: acer, installedPixels: [])
        let before = editor.draft
        editor.setChecked(Self.size(960, 540), false)
        #expect(editor.draft == before)
        #expect(editor.draft.sizes?.aspectRatio != nil)
        #expect(!editor.isDirty)
    }

    @Test func uncheckingEverythingBlocksInstall() {
        let saved = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
            sizes: .init(extra: [Self.size(1600, 900)])
        )
        let editor = ProfileEditor(saved: saved, display: Self.display(), installedPixels: [])
        editor.setChecked(Self.size(1600, 900), false)
        #expect(editor.draft.sizes?.aspectRatio == nil)
        #expect(editor.draft.sizes?.extra == nil)
        #expect(editor.blockingReason == "Choose at least one size.")
    }

    @Test func uncheckingTheDefaultSizeDropsIt() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        editor.defaultSize = .size(Self.size(1600, 900))
        editor.setChecked(Self.size(1600, 900), false)
        #expect(editor.defaultSize == .automatic && editor.draft.targetDefaultPPMM == nil)
    }

    @Test func customSizesShowOnlyOffGridSizes() {
        let saved = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
            sizes: .init(extra: [Self.size(1600, 900), Self.size(2560, 1080)])
        )
        let editor = ProfileEditor(saved: saved, display: Self.display())
        #expect(editor.customSizesText == "2560×1080")
        #expect(!editor.isDirty)

        editor.customSizesText = "2560x1080, 3440x1440"
        #expect(editor.customSizesError == nil)
        #expect(editor.customSizesText == "2560x1080, 3440x1440")
        #expect(editor.draft.sizes?.aspectRatio == nil)
        #expect(editor.draft.sizes?.extra == [
            Self.size(1600, 900),
            Self.size(2560, 1080),
            Self.size(3440, 1440),
        ])

        // Unchecking a custom row removes it from both the draft and the field.
        editor.setChecked(Self.size(2560, 1080), false)
        #expect(editor.draft.sizes?.extra == [Self.size(1600, 900), Self.size(3440, 1440)])
        #expect(editor.customSizesText == "3440×1440")
    }

    @Test func customSizesAcceptSeparatorsAndTimesSign() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        #expect(editor.customSizesText == "")
        editor.customSizesText = "2560x1080, 1600X1000  1280×720"
        #expect(editor.customSizesError == nil)
        #expect(editor.draft.sizes?.aspectRatio == nil)
        #expect(editor.draft.sizes?.extra == [
            Self.size(1280, 720),
            Self.size(1440, 810),
            Self.size(1600, 900),
            Self.size(1600, 1000),
            Self.size(1680, 945),
            Self.size(1920, 1080),
            Self.size(2560, 1080),
        ])
        editor.discard()
        #expect(editor.customSizesText == "" && !editor.isDirty)
    }

    @Test func customSizesErrorBlocks() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        let before = editor.draft
        editor.customSizesText = "abc"
        #expect(editor.customSizesError == "Not a size: abc")
        #expect(editor.draft == before)
        #expect(editor.blockingReason == "Not a size: abc")

        editor.customSizesText = "2560x1080, 12x, abc"
        #expect(editor.customSizesError == "Not a size: 12x, abc")
        #expect(editor.draft == before)

        editor.customSizesText = "2560x1080"
        #expect(editor.customSizesError == nil && editor.blockingReason == nil)
    }

    @Test func savedRangeProfileUnchangedOnLoad() {
        let saved = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
            sizes: .init(aspectRatio: .init(minWidth: 1280, maxWidth: 1920, step: 2))
        )
        let editor = ProfileEditor(saved: saved, display: Self.display())
        #expect(!editor.isDirty && !editor.needsSave)
        #expect(editor.draft.sizes?.aspectRatio != nil)
        let checkedSizes = Set(editor.checklist.rows.filter(\.isChecked).map(\.size))
        #expect(checkedSizes == Set(editor.resultingSizes))
        #expect(checkedSizes.contains(Self.size(1536, 864)))
    }

    @Test func nativeSizeNeededForListToo() {
        let saved = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA, nativeSize: nil,
            sizes: .init(extra: [Self.size(1600, 900)])
        )
        let editor = ProfileEditor(saved: saved, display: Self.display(native: nil))
        #expect(editor.needsNativeSize)
        #expect(editor.blockingReason == nil)
        #expect(editor.checklist.rows.isEmpty)
        #expect(!editor.checklist.hasOdd)
    }

    @Test func showingOddSizesIsViewStateOnly() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        #expect(!editor.showsOddSizes)
        #expect(!editor.checklist.rows.contains { $0.size == Self.size(1296, 729) })
        #expect(editor.checklist.hasOdd)

        editor.showsOddSizes = true
        #expect(editor.checklist.rows.contains { $0.size == Self.size(1296, 729) && $0.isOdd })
        #expect(!editor.isDirty)
        #expect(editor.draft.sizes?.aspectRatio != nil)
    }

    @Test func needsSaveUntilTheDraftMatchesTheSavedProfile() throws {
        let unsaved = ProfileEditor(saved: nil, display: Self.display())
        #expect(!unsaved.isDirty && unsaved.needsSave)

        let saved = try Self.fixtureProfile(vendorID: 0x472, productID: 0xEAA)
        let editor = ProfileEditor(saved: saved, display: Self.display())
        #expect(!editor.needsSave)
        editor.setChecked(Self.size(1200, 675), true)
        #expect(editor.needsSave)
        editor.discard()
        #expect(!editor.needsSave)
    }

    @Test func oversizedSizesAreTaggedWithoutBlocking() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        #expect(!editor.checklist.rows.contains { if case .tooLarge = $0.tag { true } else { false } })
        editor.customSizesText = "3200x1800"
        let row = editor.checklist.rows.first { $0.size == Self.size(3200, 1800) }
        #expect(row?.tag == .tooLarge(measured: false))
        #expect(editor.blockingReason == nil)
    }

    @Test func oversizeTagUsesTheDetectedLimit() {
        var display = Self.display()
        display.maxBackingSize = Self.size(7680, 4320)
        let editor = ProfileEditor(saved: nil, display: display)
        editor.customSizesText = "3200x1800, 3840x2400"
        let tags = Dictionary(uniqueKeysWithValues: editor.checklist.rows.map { ($0.size, $0.tag) })
        #expect(tags[Self.size(3200, 1800)] == SizeChecklistRow.Tag.none)
        #expect(tags[Self.size(3840, 2400)] == .tooLarge(measured: true))
    }

    // MARK: Default size

    @Test func pickingADefaultSizeWritesItsPPMM() throws {
        let editor = ProfileEditor(saved: nil, display: Self.dell)
        #expect(editor.showsDefaultSize)
        editor.defaultSize = .size(Self.size(2580, 1080))
        #expect(try abs(#require(editor.draft.targetDefaultPPMM) - 6.458) < 0.001)
        #expect(editor.defaultSize == .size(Self.size(2580, 1080)))
        editor.defaultSize = .automatic
        #expect(editor.draft.targetDefaultPPMM == nil)
    }

    @Test func aLoadedValueMapsToTheClosestSizeWithoutChangingIt() throws {
        var saved = try #require(DisplayProfile.defaultProfile(for: Self.dell))
        saved.targetDefaultPPMM = 6.45
        let editor = ProfileEditor(saved: saved, display: Self.dell)
        #expect(editor.defaultSize == .size(Self.size(2580, 1080)))
        #expect(editor.draft.targetDefaultPPMM == 6.45 && !editor.isDirty)
        #expect(!editor.defaultSizeOptions.contains { if case .keep = $0 { true } else { false } })
    }

    @Test func aLoadedValueThatMatchesNothingIsKept() throws {
        let dell = try Self.fixtureProfile(vendorID: 0x10AC, productID: 0xA132)
        let editor = ProfileEditor(saved: dell, display: Self.dell)
        #expect(editor.defaultSize == .keep(10.0699301))
        #expect(editor.defaultSizeOptions.first == .automatic && editor.defaultSizeOptions.last == .keep(10.0699301))
        #expect(!editor.isDirty)
    }

    @Test func theHalfPercentToleranceDecidesBetweenASizeAndKeep() throws {
        let exact = 2 * 2580 / 799.0
        for (value, expected) in [(exact * 1.0049, true), (exact * 0.9951, true), (exact * 1.0051, false), (exact * 0.9949, false)] {
            var saved = try #require(DisplayProfile.defaultProfile(for: Self.dell))
            saved.targetDefaultPPMM = value
            let editor = ProfileEditor(saved: saved, display: Self.dell)
            #expect(expected ? editor.defaultSize == .size(Self.size(2580, 1080)) : editor.defaultSize == .keep(value),
                    "\(value)")
        }
    }

    @Test func aLoadedValueSurvivesEdits() throws {
        var saved = try #require(DisplayProfile.defaultProfile(for: Self.dell))
        saved.targetDefaultPPMM = 6.45
        let editor = ProfileEditor(saved: saved, display: Self.dell)
        editor.setChecked(Self.size(2580, 1080), false)
        #expect(editor.draft.targetDefaultPPMM == 6.45)
        #expect(editor.defaultSize == .keep(6.45))
    }

    @Test func defaultSizeIsHiddenWithoutWidthOrDoubleEntries() {
        #expect(!ProfileEditor(saved: nil, display: Self.display(widthMM: nil)).showsDefaultSize)
        let editor = ProfileEditor(saved: nil, display: Self.display())
        let oneX = DisplayOverride.Variant(scale: 1, flags: [])
        let twoX = DisplayOverride.Variant(scale: 2, flags: [])
        editor.setVariant(oneX, included: true)
        #expect(editor.showsDefaultSize)
        editor.setVariant(twoX, included: false)
        #expect(!editor.showsDefaultSize)
        var saved = DisplayProfile.defaultProfile(for: Self.display())
        saved?.variants = [oneX]
        #expect(!ProfileEditor(saved: saved, display: Self.display()).showsDefaultSize)
    }

    // MARK: Editability

    @Test func acerFixtureIsEditableAndUntouched() throws {
        let acer = try Self.fixtureProfile(vendorID: 0x472, productID: 0xEAA)
        let editor = ProfileEditor(saved: acer, display: Self.display())
        #expect(editor.isEditable && !editor.isDirty)
        #expect(try Self.json(editor.draft) == Self.json(acer))
        #expect(editor.resultingSizes.first == Self.size(1280, 720) && editor.resultingSizes.last == Self.size(1920, 1080))
    }

    @Test func settersDoNothingOnProfilesThatNeedConfigJSON() throws {
        let dell = try Self.fixtureProfile(vendorID: 0x10AC, productID: 0xA132)
        let raw = DisplayProfile(vendorID: 1, productID: 2, raw: "<plist/>")
        let twoX = DisplayOverride.Variant(scale: 2, flags: [])
        let oneX = DisplayOverride.Variant(scale: 1, flags: [])
        let flagged = DisplayOverride.Variant(scale: 2, flags: [0x9, 0x200000])
        for saved in [dell, raw] {
            let editor = ProfileEditor(saved: saved, display: Self.dell)
            #expect(!editor.isEditable && !editor.isDirty)
            editor.setChecked(Self.size(2580, 1080), true)
            editor.setChecked(Self.size(2580, 1080), false)
            editor.customSizesText = "1x1"
            editor.defaultSize = .automatic
            editor.nativeSizeText = "100x100"
            editor.commitNativeSize()
            editor.setVariant(oneX, included: true)
            editor.setVariant(flagged, included: true)
            editor.setVariant(twoX, included: false)
            #expect(editor.draft == saved && !editor.isDirty)
        }
    }

    @Test func nonEditableProfilesAreNotBlockedByAnUnknownNativeSize() throws {
        let raw = DisplayProfile(vendorID: 1, productID: 2, raw: "<plist/>")
        #expect(ProfileEditor(saved: raw, display: Self.display(native: nil)).blockingReason == nil)
        let dell = try Self.fixtureProfile(vendorID: 0x10AC, productID: 0xA132)
        #expect(ProfileEditor(saved: dell, display: Self.display(native: nil)).blockingReason == nil)
        #expect(ProfileEditor(saved: dell, display: Self.dell).blockingReason == nil)
    }

    // MARK: Advanced

    @Test func variantTogglesAddRemoveAndGuardLastEntry() {
        let twoX = DisplayOverride.Variant(scale: 2, flags: [])
        let oneX = DisplayOverride.Variant(scale: 1, flags: [])
        let flagged = DisplayOverride.Variant(scale: 2, flags: [0x9, 0x200000])

        let editor = ProfileEditor(saved: nil, display: Self.display())
        #expect(editor.variants == [twoX])
        #expect(editor.otherVariants.isEmpty)
        #expect(editor.hasVariant(twoX) && !editor.hasVariant(oneX) && !editor.hasVariant(flagged))
        #expect(!editor.canToggleVariant(twoX) && editor.canToggleVariant(oneX) && editor.canToggleVariant(flagged))

        // Trying to uncheck the sole entry is ignored.
        editor.setVariant(twoX, included: false)
        #expect(editor.variants == [twoX] && !editor.isDirty)

        // Checking appends in order; checking again is a no-op.
        editor.setVariant(oneX, included: true)
        editor.setVariant(oneX, included: true)
        editor.setVariant(flagged, included: true)
        #expect(editor.variants == [twoX, oneX, flagged])
        #expect(editor.canToggleVariant(twoX) && editor.canToggleVariant(oneX) && editor.canToggleVariant(flagged))
        #expect(editor.isDirty)

        // Unchecking back to plain 2x normalizes to clean.
        editor.setVariant(oneX, included: false)
        editor.setVariant(flagged, included: false)
        #expect(editor.variants == [twoX])
        #expect(!editor.canToggleVariant(twoX))
        #expect(!editor.isDirty)

        // Can uncheck 2x once another entry is checked; the remaining entry then becomes locked.
        editor.setVariant(oneX, included: true)
        editor.setVariant(twoX, included: false)
        #expect(editor.variants == [oneX])
        #expect(!editor.canToggleVariant(oneX) && editor.canToggleVariant(twoX))
        editor.setVariant(oneX, included: false)
        #expect(editor.variants == [oneX])

        editor.discard()
        #expect(editor.variants == [twoX] && !editor.isDirty)
    }

    @Test func otherVariantsAreReportedAndPreservedWhileCheckboxesWork() throws {
        let twoX = DisplayOverride.Variant(scale: 2, flags: [])
        let oneX = DisplayOverride.Variant(scale: 1, flags: [])
        let legacy = DisplayOverride.Variant(scale: 2, flags: [0x4, 0x800000])

        // Non-editable Dell fixture still reports its legacy entry as otherVariants.
        let dell = try Self.fixtureProfile(vendorID: 0x10AC, productID: 0xA132)
        let dellEditor = ProfileEditor(saved: dell, display: Self.dell)
        #expect(dellEditor.otherVariants == [legacy])

        // Editable profile with a legacy entry keeps it untouched while checkboxes toggle their own.
        var saved = try #require(DisplayProfile.defaultProfile(for: Self.display()))
        saved.variants = [twoX, legacy]
        let editor = ProfileEditor(saved: saved, display: Self.display())
        #expect(editor.otherVariants == [legacy])
        #expect(editor.canToggleVariant(twoX))

        editor.setVariant(twoX, included: false)
        #expect(editor.variants == [legacy] && editor.otherVariants == [legacy])
        #expect(!editor.hasVariant(twoX) && editor.isDirty)

        editor.setVariant(oneX, included: true)
        #expect(editor.variants == [legacy, oneX] && editor.otherVariants == [legacy])

        editor.discard()
        #expect(editor.variants == [twoX, legacy] && !editor.isDirty)
    }

    @Test func nativeSizeShowsTheDraftsOrTheDetectedSize() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        #expect(editor.nativeSizeText == "1920x1080" && editor.canResetNativeSize)
        editor.nativeSizeText = "1920x"
        editor.commitNativeSize()
        #expect(editor.nativeSizeError != nil && editor.blockingReason != nil && editor.nativeSizeText == "1920x")
        editor.nativeSizeText = "2560x1440"
        editor.commitNativeSize()
        #expect(editor.nativeSizeError == nil && editor.draft.nativeSize == Self.size(2560, 1440))
        editor.resetNativeSize()
        #expect(editor.draft.nativeSize == Self.size(1920, 1080) && editor.nativeSizeText == "1920x1080")
    }

    @Test func aTypedNativeSizeBlocksUntilItIsCommitted() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        let draft = editor.draft
        editor.nativeSizeText = "2560x1440"
        #expect(editor.draft == draft && editor.nativeSizeText == "2560x1440")
        #expect(editor.blockingReason == "Press Return to use the native size you typed.")

        editor.commitNativeSize()
        #expect(editor.draft.nativeSize == Self.size(2560, 1440) && editor.blockingReason == nil)
    }

    @Test func typingTheCommittedSizeAgainIsNotPending() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        editor.nativeSizeText = "1920x10"
        editor.nativeSizeText = "1920x1080"
        #expect(editor.blockingReason == nil && editor.nativeSizeError == nil)
    }

    @Test func discardingDropsATypedNativeSize() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        editor.nativeSizeText = "2560x1440"
        editor.discard()
        #expect(editor.nativeSizeText == "1920x1080" && editor.blockingReason == nil)
    }

    @Test func unknownNativeSizeBlocksUntilEntered() {
        let editor = ProfileEditor(saved: nil, display: Self.display(native: nil))
        #expect(editor.needsNativeSize && editor.blockingReason != nil && !editor.canResetNativeSize)
        #expect(editor.draft.nativeSize == nil && editor.draft.sizes == nil && editor.draft.name == "Acer")
        editor.nativeSizeText = "1920x1080"
        #expect(editor.draft.sizes == nil && editor.blockingReason != nil)
        editor.commitNativeSize()
        #expect(!editor.needsNativeSize && editor.blockingReason == nil)
        #expect(!editor.resultingSizes.isEmpty)
    }

    // MARK: Dirty tracking

    @Test func discardAndMarkSaved() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        editor.customSizesText = "2560x1080"
        #expect(editor.isDirty)
        editor.discard()
        #expect(!editor.isDirty && editor.customSizesText == "")
        editor.customSizesText = "2560x1080"
        editor.markSaved(editor.draft)
        #expect(!editor.isDirty && editor.saved == editor.draft)
        editor.markSaved(nil)
        #expect(editor.saved == nil)
    }

    @Test func updatingTheDisplayKeepsTheDraft() {
        let editor = ProfileEditor(saved: nil, display: Self.display(widthMM: nil))
        editor.customSizesText = "2560x1080"
        let draft = editor.draft
        editor.update(display: Self.display(widthMM: 344), installedPixels: [Self.size(3200, 1800)])
        #expect(editor.draft == draft && editor.showsDefaultSize && editor.installedPixels == [Self.size(3200, 1800)])
    }

    @Test func pendingNativeTextAndBadCustomSizesMarkDirtyWithoutNeedingSave() throws {
        let saved = try Self.fixtureProfile(vendorID: 0x472, productID: 0xEAA)
        let editor = ProfileEditor(saved: saved, display: Self.display())
        #expect(!editor.isDirty && !editor.needsSave)

        editor.nativeSizeText = "2560x1440"
        #expect(editor.isDirty && !editor.needsSave)
        editor.nativeSizeText = "1920x1080"
        #expect(!editor.isDirty && !editor.needsSave)

        editor.customSizesText = "not-a-size"
        #expect(editor.isDirty && !editor.needsSave)
        editor.discard()
        #expect(!editor.isDirty && !editor.needsSave)
    }

    @Test func uncheckingUnsavedDefaultSizeFallsBackToAutomaticAndSavedKeepsIt() {
        let hiDPI = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800), refreshRate: 60)
        let editor = ProfileEditor(saved: nil, display: Self.display(current: hiDPI))
        #expect(editor.defaultSize == .size(Self.size(1600, 900)))
        editor.setChecked(Self.size(1600, 900), false)
        #expect(editor.defaultSize == .automatic && editor.draft.targetDefaultPPMM == nil)

        // Discarding restores the unsaved default and unchecking again still falls back to automatic.
        editor.discard()
        #expect(editor.defaultSize == .size(Self.size(1600, 900)))
        editor.setChecked(Self.size(1600, 900), false)
        #expect(editor.defaultSize == .automatic && editor.draft.targetDefaultPPMM == nil)

        // Seeding via setNativeSize also tracks the default as unsaved.
        let unknown = ProfileEditor(saved: nil, display: Self.display(native: nil, current: hiDPI))
        unknown.nativeSizeText = "1920x1080"
        unknown.commitNativeSize()
        #expect(unknown.defaultSize == .size(Self.size(1600, 900)))
        unknown.setChecked(Self.size(1600, 900), false)
        #expect(unknown.defaultSize == .automatic && unknown.draft.targetDefaultPPMM == nil)

        // Once saved, unchecking a previously picked default keeps the saved value.
        let saving = ProfileEditor(saved: nil, display: Self.display())
        saving.defaultSize = .size(Self.size(1600, 900))
        let savedPPMM = saving.draft.targetDefaultPPMM
        saving.markSaved(saving.draft)
        saving.setChecked(Self.size(1600, 900), false)
        #expect(saving.draft.targetDefaultPPMM == savedPPMM)
        if let savedPPMM { #expect(saving.defaultSize == .keep(savedPPMM)) }
    }

    @Test func nonPositiveTargetDefaultPPMMIsKeptNotMatched() throws {
        for badValue in [-6.45, 0.0] {
            var saved = try #require(DisplayProfile.defaultProfile(for: Self.dell))
            saved.targetDefaultPPMM = badValue
            let editor = ProfileEditor(saved: saved, display: Self.dell)
            #expect(editor.defaultSize == .keep(badValue), "\(badValue)")
        }
    }
}
