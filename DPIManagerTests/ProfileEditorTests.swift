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
                                widthMM: Double? = 344) -> Display {
        Display(id: vendor, vendorID: vendor, productID: product, name: name,
                nativeSize: native, isBuiltin: false, isMain: false,
                currentMode: current, physicalWidthMM: widthMM)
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

    @Test func pickingEndpointsWritesMinAndMaxWidth() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        editor.smallest = Self.size(1440, 810)
        editor.largest = Self.size(1680, 945)
        #expect(editor.draft.sizes?.aspectRatio?.minWidth == 1440 && editor.draft.sizes?.aspectRatio?.maxWidth == 1680)
        #expect(editor.resultingSizes.first == Self.size(1440, 810) && editor.resultingSizes.last == Self.size(1680, 945))
        #expect(editor.smallest == Self.size(1440, 810) && editor.largest == Self.size(1680, 945))
        #expect(editor.isDirty)
    }

    @Test func needsSaveUntilTheDraftMatchesTheSavedProfile() throws {
        let unsaved = ProfileEditor(saved: nil, display: Self.display())
        #expect(!unsaved.isDirty && unsaved.needsSave)

        let saved = try Self.fixtureProfile(vendorID: 0x472, productID: 0xEAA)
        let editor = ProfileEditor(saved: saved, display: Self.display())
        #expect(!editor.needsSave)
        editor.smallest = Self.size(1440, 810)
        #expect(editor.needsSave)
        editor.discard()
        #expect(!editor.needsSave)
    }

    @Test func pickingPastTheOtherEndpointMovesIt() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        editor.largest = Self.size(1600, 900)
        editor.smallest = Self.size(1680, 945)
        #expect(editor.draft.sizes?.aspectRatio?.minWidth == 1680 && editor.draft.sizes?.aspectRatio?.maxWidth == 1680)
        editor.largest = Self.size(1440, 810)
        #expect(editor.draft.sizes?.aspectRatio?.minWidth == 1440 && editor.draft.sizes?.aspectRatio?.maxWidth == 1440)
    }

    @Test func candidatesAreOnTheStepGridAnchoredAtTheTop() {
        let saved = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
            sizes: .init(aspectRatio: .init(minWidth: 1280, maxWidth: 1920, step: 2))
        )
        let editor = ProfileEditor(saved: saved, display: Self.display())
        let candidates = editor.candidateSizes
        #expect(candidates.first == Self.size(960, 540) && candidates.last == Self.size(1920, 1080))
        #expect(candidates.count == 31)
        #expect(!candidates.contains(Self.size(976, 549)))
    }

    @Test func candidatesIncludeEndpointsOffTheGridAndRange() throws {
        // Acer fixture: minWidth 1280, no step, no maxWidth. Step 1 gives every size.
        let acer = try Self.fixtureProfile(vendorID: 0x472, productID: 0xEAA)
        #expect(ProfileEditor(saved: acer, display: Self.display()).candidateSizes.count == 61)

        var saved = acer
        saved.sizes?.aspectRatio = .init(minWidth: 800, maxWidth: 1000, step: 2)
        let candidates = ProfileEditor(saved: saved, display: Self.display()).candidateSizes
        #expect(candidates.first == Self.size(800, 450) && candidates.last == Self.size(1920, 1080))
        #expect(candidates.contains(Self.size(992, 558)))

        // k = 63 is off the step-2 grid anchored at 120 and outside the saved range's own grid.
        saved.sizes?.aspectRatio = .init(minWidth: 1008, maxWidth: 1008, step: 2)
        let offGrid = ProfileEditor(saved: saved, display: Self.display()).candidateSizes
        #expect(offGrid.contains(Self.size(1008, 567)) && !candidates.contains(Self.size(1008, 567)))
        #expect(candidates == candidates.sorted { $0.width < $1.width } && Set(candidates).count == candidates.count)
    }

    @Test func extraSizesAcceptSeparatorsAndTimesSign() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        #expect(editor.extraSizesText == "")
        editor.extraSizesText = "2560x1080, 1600X1000  1280×720"
        #expect(editor.extraSizesError == nil)
        #expect(editor.draft.sizes?.extra == [Self.size(2560, 1080), Self.size(1600, 1000), Self.size(1280, 720)])
        editor.extraSizesText = ""
        #expect(editor.draft.sizes?.extra == nil && !editor.isDirty)
    }

    @Test func badExtraSizeLeavesTheDraftAndBlocks() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        let before = editor.draft
        editor.extraSizesText = "2560x1080, 12x, abc"
        #expect(editor.extraSizesError == "Not a size: 12x, abc")
        #expect(editor.draft == before)
        #expect(editor.blockingReason != nil)
        editor.extraSizesText = "2560x1080"
        #expect(editor.extraSizesError == nil && editor.blockingReason == nil)
    }

    @Test func wideSizesWarnWithoutBlocking() {
        let editor = ProfileEditor(saved: nil, display: Self.display())
        #expect(editor.wideSizeWarning == nil)
        editor.extraSizesText = "3200x1800"
        #expect(editor.wideSizeWarning == "Wider than the 6144-pixel HiDPI limit of base M1 and M2 Macs; may not appear on those.")
        #expect(editor.blockingReason == nil)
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

    @Test func narrowingPastAPickedSizeFallsBackToAutomatic() {
        let editor = ProfileEditor(saved: nil, display: Self.dell)
        editor.defaultSize = .size(Self.size(2580, 1080))
        editor.smallest = Self.size(3010, 1260)
        #expect(editor.defaultSize == .automatic && editor.draft.targetDefaultPPMM == nil)
    }

    @Test func aLoadedValueSurvivesEdits() throws {
        var saved = try #require(DisplayProfile.defaultProfile(for: Self.dell))
        saved.targetDefaultPPMM = 6.45
        let editor = ProfileEditor(saved: saved, display: Self.dell)
        editor.smallest = Self.size(3010, 1260)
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
        #expect(editor.smallest == Self.size(1280, 720) && editor.largest == Self.size(1920, 1080))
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
            editor.smallest = Self.size(2752, 1152)
            editor.largest = Self.size(2752, 1152)
            editor.includeOddSizes = false
            editor.extraSizesText = "1x1"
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
        editor.extraSizesText = "2560x1080"
        #expect(editor.isDirty)
        editor.discard()
        #expect(!editor.isDirty && editor.extraSizesText == "")
        editor.extraSizesText = "2560x1080"
        editor.markSaved(editor.draft)
        #expect(!editor.isDirty && editor.saved == editor.draft)
        editor.markSaved(nil)
        #expect(editor.saved == nil)
    }

    @Test func updatingTheDisplayKeepsTheDraft() {
        let editor = ProfileEditor(saved: nil, display: Self.display(widthMM: nil))
        editor.extraSizesText = "2560x1080"
        let draft = editor.draft
        editor.update(display: Self.display(widthMM: 344))
        #expect(editor.draft == draft && editor.showsDefaultSize)
    }

    @Test func pendingNativeTextAndBadExtraSizesMarkDirtyWithoutNeedingSave() throws {
        let saved = try Self.fixtureProfile(vendorID: 0x472, productID: 0xEAA)
        let editor = ProfileEditor(saved: saved, display: Self.display())
        #expect(!editor.isDirty && !editor.needsSave)

        editor.nativeSizeText = "2560x1440"
        #expect(editor.isDirty && !editor.needsSave)
        editor.nativeSizeText = "1920x1080"
        #expect(!editor.isDirty && !editor.needsSave)

        editor.extraSizesText = "not-a-size"
        #expect(editor.isDirty && !editor.needsSave)
        editor.discard()
        #expect(!editor.isDirty && !editor.needsSave)
    }

    @Test func stepGridPicksResolveExactlyForOffGridSavedRanges() {
        let cases: [(PixelSize, UInt32, UInt32, UInt32)] = [
            (Self.size(1920, 1080), 1296, 1920, 2),
            (Self.size(3000, 2000), 2000, 3000, 11),
        ]
        for (native, minWidth, maxWidth, step) in cases {
            let saved = DisplayProfile(vendorID: 0x472, productID: 0xEAA, nativeSize: native,
                                       sizes: .init(aspectRatio: .init(minWidth: minWidth, maxWidth: maxWidth, step: step)))
            let display = Self.display(native: native)
            let initial = ProfileEditor(saved: saved, display: display)
            let candidates = initial.candidateSizes
            #expect(!candidates.isEmpty)

            for candidate in candidates {
                let largestEditor = ProfileEditor(saved: saved, display: display)
                largestEditor.largest = candidate
                #expect(largestEditor.largest == candidate, "\(native) largest=\(candidate)")
                #expect(largestEditor.resultingSizes.contains(candidate), "\(native) missing largest \(candidate)")

                let smallestEditor = ProfileEditor(saved: saved, display: display)
                let originalLargest = smallestEditor.largest
                smallestEditor.smallest = candidate
                #expect(smallestEditor.smallest == candidate, "\(native) smallest=\(candidate)")
                if let originalLargest, candidate.width <= originalLargest.width {
                    #expect(smallestEditor.largest == originalLargest, "\(native) smallest=\(candidate) dropped largest \(originalLargest)")
                }
            }
        }
    }

    @Test func pickingSmallestAboveImplicitMaxDoesNotEmptyRange() {
        let saved = DisplayProfile(vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(2560, 1440),
                                   sizes: .init(aspectRatio: .init(minWidth: 1600, maxWidth: nil)))
        let editor = ProfileEditor(saved: saved, display: Self.display(native: Self.size(2560, 1440)))
        editor.nativeSizeText = "1920x1080"
        editor.commitNativeSize()
        #expect(editor.candidateSizes.contains(Self.size(2560, 1440)))

        editor.smallest = Self.size(2560, 1440)
        #expect(editor.resultingSizes == [Self.size(2560, 1440)])
        #expect(editor.smallest == Self.size(2560, 1440) && editor.largest == Self.size(2560, 1440))

        // An empty saved range (inverted bounds or step 0) also resolves cleanly to any picked size.
        let inverted = DisplayProfile(vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
                                      sizes: .init(aspectRatio: .init(minWidth: 1616, maxWidth: 1280, step: 2)))
        let invertedEditor = ProfileEditor(saved: inverted, display: Self.display())
        #expect(invertedEditor.smallest == nil && invertedEditor.largest == nil)
        invertedEditor.largest = Self.size(1920, 1080)
        #expect(invertedEditor.smallest == Self.size(1920, 1080) && invertedEditor.largest == Self.size(1920, 1080))
    }

    @Test func savedEndpointsOfDifferentAspectRatioAreNotOffered() {
        let saved = DisplayProfile(vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(2560, 1440),
                                   sizes: .init(aspectRatio: .init(minWidth: 1600, maxWidth: nil)))
        let editor = ProfileEditor(saved: saved, display: Self.display(native: Self.size(2560, 1440)))
        editor.nativeSizeText = "1920x1200"
        editor.commitNativeSize()
        let ratio = Self.size(1920, 1200).reducedRatio
        #expect(!editor.candidateSizes.isEmpty)
        #expect(editor.candidateSizes.allSatisfy { $0.reducedRatio == ratio })
    }

    @Test func narrowingPastUnsavedDefaultSizeFallsBackToAutomaticAndSavedKeepsIt() {
        let hiDPI = DisplayMode(pointSize: Self.size(1600, 900), pixelSize: Self.size(3200, 1800), refreshRate: 60)
        let editor = ProfileEditor(saved: nil, display: Self.display(current: hiDPI))
        #expect(editor.defaultSize == .size(Self.size(1600, 900)))
        editor.smallest = Self.size(1680, 945)
        #expect(editor.defaultSize == .automatic && editor.draft.targetDefaultPPMM == nil)

        // Discarding restores the unsaved default and narrowing again still falls back to automatic.
        editor.discard()
        #expect(editor.defaultSize == .size(Self.size(1600, 900)))
        editor.smallest = Self.size(1680, 945)
        #expect(editor.defaultSize == .automatic && editor.draft.targetDefaultPPMM == nil)

        // Seeding via setNativeSize also tracks the default as unsaved.
        let unknown = ProfileEditor(saved: nil, display: Self.display(native: nil, current: hiDPI))
        unknown.nativeSizeText = "1920x1080"
        unknown.commitNativeSize()
        #expect(unknown.defaultSize == .size(Self.size(1600, 900)))
        unknown.smallest = Self.size(1680, 945)
        #expect(unknown.defaultSize == .automatic && unknown.draft.targetDefaultPPMM == nil)

        // Once saved, narrowing past a previously picked default keeps the saved value.
        let saving = ProfileEditor(saved: nil, display: Self.display())
        saving.defaultSize = .size(Self.size(1600, 900))
        let savedPPMM = saving.draft.targetDefaultPPMM
        saving.markSaved(saving.draft)
        saving.smallest = Self.size(1680, 945)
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

    // MARK: Even-only filter

    @Test func newDisplayStartsWithOddSizesExcluded() {
        let editor = ProfileEditor(saved: nil, display: Self.dell)
        #expect(!editor.includeOddSizes && editor.showsIncludeOddSizes)
        #expect(editor.candidateSizes == [
            Self.size(1720, 720), Self.size(2150, 900), Self.size(2580, 1080), Self.size(3010, 1260),
        ])
        #expect(editor.resultingSizes == [
            Self.size(2150, 900), Self.size(2580, 1080), Self.size(3010, 1260),
        ])
    }

    @Test func uncheckingOddSizesSnapsEndpointsAndRecheckingRestoresCandidates() throws {
        // Dell range with odd sizes: 2064x864 .. 3053x1278 -> even candidates 1720, 2150, 2580, 3010.
        let saved = DisplayProfile(
            name: "Dell", vendorID: 0x10AC, productID: 0xA132, nativeSize: Self.size(3440, 1440),
            sizes: .init(aspectRatio: .init(minWidth: 2064, maxWidth: 3053, step: 1))
        )
        let editor = ProfileEditor(saved: saved, display: Self.dell)
        let fullCandidates = editor.candidateSizes
        #expect(editor.includeOddSizes && editor.showsIncludeOddSizes)

        editor.includeOddSizes = false
        #expect(!editor.includeOddSizes)
        #expect(editor.draft.sizes?.aspectRatio?.evenOnly == true)
        #expect(editor.candidateSizes == [
            Self.size(1720, 720), Self.size(2150, 900), Self.size(2580, 1080), Self.size(3010, 1260),
        ])
        #expect(editor.smallest == Self.size(2150, 900) && editor.largest == Self.size(3010, 1260))
        #expect(editor.resultingSizes == [Self.size(2150, 900), Self.size(2580, 1080), Self.size(3010, 1260)])
        #expect(editor.isDirty)

        // Re-checking restores the full candidate list and keeps the snapped endpoints.
        editor.includeOddSizes = true
        #expect(editor.includeOddSizes)
        #expect(editor.draft.sizes?.aspectRatio?.evenOnly == nil)
        #expect(editor.candidateSizes == fullCandidates)
        #expect(editor.smallest == Self.size(2150, 900) && editor.largest == Self.size(3010, 1260))
        #expect(editor.isDirty)

        // Discard restores the original range and dirty state.
        editor.discard()
        #expect(editor.includeOddSizes && !editor.isDirty)
        #expect(editor.smallest == Self.size(2064, 864) && editor.largest == Self.size(3053, 1278))
    }

    @Test func snappingFallsBackToNearestEvenCandidateWhenRangeHasNoEvenSizes() {
        // 1920x1080 even candidates: 960, 1200, 1280, 1440, 1600, 1680, 1920.
        // [1296, 1424] has no even size inside; nearest to 1296 is 1280.
        let nearerBelow = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
            sizes: .init(aspectRatio: .init(minWidth: 1296, maxWidth: 1424))
        )
        let editorBelow = ProfileEditor(saved: nearerBelow, display: Self.display())
        editorBelow.includeOddSizes = false
        #expect(editorBelow.smallest == Self.size(1280, 720) && editorBelow.largest == Self.size(1280, 720))
        #expect(editorBelow.resultingSizes == [Self.size(1280, 720)])

        // [1392, 1424] has no even size inside; nearest to 1392 is 1440.
        let nearerAbove = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
            sizes: .init(aspectRatio: .init(minWidth: 1392, maxWidth: 1424))
        )
        let editorAbove = ProfileEditor(saved: nearerAbove, display: Self.display())
        editorAbove.includeOddSizes = false
        #expect(editorAbove.smallest == Self.size(1440, 810) && editorAbove.largest == Self.size(1440, 810))
        #expect(editorAbove.resultingSizes == [Self.size(1440, 810)])
    }

    @Test func uncheckingOddSizesWritesDetectedNativeSizeWhenDraftHasNone() throws {
        let saved = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA, nativeSize: nil,
            sizes: .init(aspectRatio: .init(minWidth: 1280, maxWidth: 1920))
        )
        let editor = ProfileEditor(saved: saved, display: Self.display(native: Self.size(1920, 1080)))
        #expect(editor.draft.nativeSize == nil)

        editor.includeOddSizes = false
        #expect(editor.draft.nativeSize == Self.size(1920, 1080))
        #expect(try editor.draft.override().sizes == [
            Self.size(1280, 720), Self.size(1440, 810), Self.size(1600, 900),
            Self.size(1680, 945), Self.size(1920, 1080),
        ])
        #expect(editor.isDirty)

        editor.discard()
        #expect(editor.draft.nativeSize == nil && editor.includeOddSizes && !editor.isDirty)
    }

    @Test func uncheckingOddSizesDropsRemovedPickedDefaultSize() {
        let saved = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
            sizes: .init(aspectRatio: .init(minWidth: 1280, maxWidth: 1920, step: 2))
        )
        let editor = ProfileEditor(saved: saved, display: Self.display())
        editor.defaultSize = .size(Self.size(1536, 864))
        editor.includeOddSizes = false
        #expect(editor.defaultSize == .automatic && editor.draft.targetDefaultPPMM == nil)

        // Picking an even default size survives toggling off odd sizes,
        // and picking 1680x945 (off step 2) drops when odd sizes are re-enabled.
        editor.defaultSize = .size(Self.size(1680, 945))
        editor.includeOddSizes = true
        #expect(editor.defaultSize == .automatic && editor.draft.targetDefaultPPMM == nil)
    }

    @Test func includeOddSizesToggleIsHiddenWithoutCandidatesOrRange() {
        // Unknown native size: no candidates.
        let unknown = ProfileEditor(saved: nil, display: Self.display(native: nil))
        #expect(!unknown.showsIncludeOddSizes)

        // Extra-only profile: candidates exist, but no aspect-ratio range.
        let extraOnly = DisplayProfile(
            vendorID: 0x472, productID: 0xEAA, nativeSize: Self.size(1920, 1080),
            sizes: .init(extra: [Self.size(1600, 900)])
        )
        let extraEditor = ProfileEditor(saved: extraOnly, display: Self.display())
        #expect(!extraEditor.candidateSizes.isEmpty && !extraEditor.showsIncludeOddSizes)
        extraEditor.includeOddSizes = false
        #expect(extraEditor.draft == extraOnly && !extraEditor.isDirty)
    }
}
