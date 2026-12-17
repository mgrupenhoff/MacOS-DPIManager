import Testing
@testable import DPIManager

struct SizeChecklistTests {
    private let acerNative = PixelSize(width: 1920, height: 1080)

    private func size(_ width: UInt32, _ height: UInt32) -> PixelSize {
        PixelSize(width: width, height: height)
    }

    private func hiDPI(_ width: UInt32, _ height: UInt32, rate: Double = 60, usable: Bool = true) -> DisplayMode {
        DisplayMode(pointSize: size(width, height),
                    pixelSize: size(width * 2, height * 2),
                    refreshRate: rate,
                    isUsableForDesktop: usable)
    }

    private func oneX(_ width: UInt32, _ height: UInt32, rate: Double = 60, usable: Bool = true) -> DisplayMode {
        DisplayMode(pointSize: size(width, height),
                    pixelSize: size(width, height),
                    refreshRate: rate,
                    isUsableForDesktop: usable)
    }

    @Test func evenGridForAcer() {
        let checklist = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: [],
            current: nil,
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )

        #expect(checklist.rows.map(\.size) == [
            size(960, 540),
            size(1200, 675),
            size(1280, 720),
            size(1440, 810),
            size(1600, 900),
            size(1680, 945),
            size(1920, 1080),
        ])
        #expect(checklist.rows.allSatisfy { !$0.isChecked && !$0.isLocked && !$0.isOdd && !$0.isInUse && $0.tag == .none })
        #expect(checklist.hiddenRemovedOddCount == 0)
        #expect(checklist.hasOdd)
    }

    @Test func lockedWhenOfferedWithoutOverride() {
        let checklist = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: [hiDPI(1600, 900), hiDPI(960, 540), hiDPI(1296, 729)],
            current: nil,
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )

        let row960 = checklist.rows.first { $0.size == size(960, 540) }
        let row1600 = checklist.rows.first { $0.size == size(1600, 900) }
        let row1296 = checklist.rows.first { $0.size == size(1296, 729) }
        let row1440 = checklist.rows.first { $0.size == size(1440, 810) }

        #expect(row960 == SizeChecklistRow(
            size: size(960, 540), isChecked: true, isLocked: true, isOdd: false, isInUse: false, tag: .ownedByMacOS
        ))
        #expect(row1600 == SizeChecklistRow(
            size: size(1600, 900), isChecked: true, isLocked: true, isOdd: false, isInUse: false, tag: .ownedByMacOS
        ))
        // Locked odd sizes hide with the other odd sizes, and aren't counted as removed.
        #expect(row1296 == nil)
        #expect(row1440 == SizeChecklistRow(
            size: size(1440, 810), isChecked: false, isLocked: false, isOdd: false, isInUse: false, tag: .none
        ))
        #expect(checklist.hiddenRemovedOddCount == 0)
    }

    @Test func overrideSizesAreRemovable() {
        let modes = [hiDPI(1600, 900)]
        let installed: Set<PixelSize> = [size(3200, 1800)]

        let unchecked = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: modes,
            current: nil,
            installedPixels: installed,
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )
        #expect(unchecked.rows.first { $0.size == size(1600, 900) } == SizeChecklistRow(
            size: size(1600, 900), isChecked: false, isLocked: false, isOdd: false, isInUse: false, tag: .willBeRemoved
        ))

        let checked = SizeChecklist.make(
            native: acerNative,
            checked: [size(1600, 900)],
            modes: modes,
            current: nil,
            installedPixels: installed,
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )
        #expect(checked.rows.first { $0.size == size(1600, 900) } == SizeChecklistRow(
            size: size(1600, 900), isChecked: true, isLocked: false, isOdd: false, isInUse: false, tag: .availableNow
        ))
    }

    @Test func unreadableOverrideLocksNothing() {
        let modes = [hiDPI(1600, 900), hiDPI(1296, 729)]

        let unchecked = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: modes,
            current: nil,
            installedPixels: nil,
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )
        #expect(unchecked.rows.allSatisfy { !$0.isLocked })
        #expect(unchecked.rows.first { $0.size == size(1600, 900) } == SizeChecklistRow(
            size: size(1600, 900), isChecked: false, isLocked: false, isOdd: false, isInUse: false, tag: .willBeRemoved
        ))
        #expect(unchecked.hiddenRemovedOddCount == 1)

        let checked = SizeChecklist.make(
            native: acerNative,
            checked: [size(1600, 900)],
            modes: modes,
            current: nil,
            installedPixels: nil,
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )
        #expect(checked.rows.allSatisfy { !$0.isLocked })
        #expect(checked.rows.first { $0.size == size(1600, 900) } == SizeChecklistRow(
            size: size(1600, 900), isChecked: true, isLocked: false, isOdd: false, isInUse: false, tag: .availableNow
        ))
    }

    @Test func hiddenOddOfferedSizesAreCounted() {
        let modes = [hiDPI(1296, 729), hiDPI(1600, 900)]
        let installed: Set<PixelSize> = [size(2592, 1458), size(3200, 1800)]
        let checked: Set<PixelSize> = [size(1600, 900)]

        let hidden = SizeChecklist.make(
            native: acerNative,
            checked: checked,
            modes: modes,
            current: nil,
            installedPixels: installed,
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )
        #expect(!hidden.rows.contains { $0.size == size(1296, 729) })
        #expect(hidden.hiddenRemovedOddCount == 1)
        #expect(hidden.hasOdd)

        let shown = SizeChecklist.make(
            native: acerNative,
            checked: checked,
            modes: modes,
            current: nil,
            installedPixels: installed,
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: true
        )
        #expect(shown.rows.first { $0.size == size(1296, 729) } == SizeChecklistRow(
            size: size(1296, 729), isChecked: false, isLocked: false, isOdd: true, isInUse: false, tag: .willBeRemoved
        ))
        #expect(shown.hiddenRemovedOddCount == 0)
        #expect(shown.hasOdd)
    }

    @Test func checkedOddAndCustomSizesAlwaysShow() {
        let checklist = SizeChecklist.make(
            native: acerNative,
            checked: [size(1296, 729), size(2560, 1080)],
            modes: [],
            current: nil,
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )

        #expect(checklist.rows.first { $0.size == size(1296, 729) } == SizeChecklistRow(
            size: size(1296, 729), isChecked: true, isLocked: false, isOdd: true, isInUse: false, tag: .none
        ))
        #expect(checklist.rows.first { $0.size == size(2560, 1080) } == SizeChecklistRow(
            size: size(2560, 1080), isChecked: true, isLocked: false, isOdd: true, isInUse: false, tag: .none
        ))
        #expect(checklist.hiddenRemovedOddCount == 0)
    }

    @Test func offShapeOfferedSizesIgnored() {
        let checklist = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: [hiDPI(1280, 800), hiDPI(1440, 808), oneX(1600, 900)],
            current: nil,
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: true
        )

        #expect(!checklist.rows.contains { $0.size == size(1280, 800) })
        // Near-ratio offered mode (within 1%) is included and locked when no override is installed.
        #expect(checklist.rows.first { $0.size == size(1440, 808) } == SizeChecklistRow(
            size: size(1440, 808), isChecked: true, isLocked: true, isOdd: false, isInUse: false, tag: .ownedByMacOS
        ))
        // 1x mode is not offered.
        #expect(checklist.rows.first { $0.size == size(1600, 900) } == SizeChecklistRow(
            size: size(1600, 900), isChecked: false, isLocked: false, isOdd: false, isInUse: false, tag: .none
        ))
    }

    @Test func inUseMarksCurrentSharpMode() {
        let sharp = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: [],
            current: hiDPI(1600, 900),
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )
        #expect(sharp.rows.filter(\.isInUse).map(\.size) == [size(1600, 900)])

        let nonSharp = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: [],
            current: oneX(1920, 1080),
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )
        #expect(nonSharp.rows.allSatisfy { !$0.isInUse })
    }

    @Test func nonDesktopModesAreNotOffered() {
        let checklist = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: [hiDPI(1920, 1080, usable: false)],
            current: nil,
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )

        #expect(checklist.rows.first { $0.size == size(1920, 1080) } == SizeChecklistRow(
            size: size(1920, 1080), isChecked: false, isLocked: false, isOdd: false, isInUse: false, tag: .none
        ))
    }

    @Test func gridCapsAtHalfMaxBackingWidthAndSortsByWidthThenHeight() {
        let fourK = size(3840, 2160)
        let checklist = SizeChecklist.make(
            native: fourK,
            checked: [size(2560, 1600), size(2560, 1080)],
            modes: [],
            current: nil,
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )

        #expect(checklist.rows.first?.size == size(1920, 1080))
        #expect(checklist.rows.last?.size == size(2880, 1620))
        let at2560 = checklist.rows.filter { $0.size.width == 2560 }.map(\.size)
        #expect(at2560 == [size(2560, 1080), size(2560, 1440), size(2560, 1600)])

        let withOdd = SizeChecklist.make(
            native: fourK,
            checked: [],
            modes: [],
            current: nil,
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: true
        )
        #expect(withOdd.rows.first?.size == size(1920, 1080))
        #expect(withOdd.rows.last?.size == size(3072, 1728))
    }

    @Test func hasOddReflectsToggleableOddRowsOnly() {
        // 4x2 grid is [2x1, 4x2], both even; a checked odd custom size is always shown, so nothing toggles.
        let checklist = SizeChecklist.make(
            native: size(4, 2),
            checked: [size(5, 2)],
            modes: [],
            current: nil,
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )

        #expect(checklist.rows.map(\.size) == [size(2, 1), size(4, 2), size(5, 2)])
        #expect(!checklist.hasOdd)
        #expect(checklist.hiddenRemovedOddCount == 0)
    }

    @Test func modesBuiltOnOverrideEntriesAreNotLocked() {
        // macOS turns the override's 1x entry 1872×1053 into a HiDPI 936×527 mode.
        let fromEntry = DisplayMode(pointSize: size(936, 527), pixelSize: size(1872, 1053),
                                    refreshRate: 60, isUsableForDesktop: true)
        let checklist = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: [fromEntry, hiDPI(960, 540)],
            current: nil,
            installedPixels: [size(1872, 1053), size(1920, 1080)],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: true
        )

        let row936 = checklist.rows.first { $0.size == size(936, 527) }
        #expect(row936?.isLocked == false)
        #expect(row936?.tag == .willBeRemoved)
        // A mode on the native pixels stays macOS's own even when the file lists them too.
        let row960 = checklist.rows.first { $0.size == size(960, 540) }
        #expect(row960?.isLocked == true)
        #expect(row960?.tag == .ownedByMacOS)
    }

    @Test func lockedOddSizesHideWithTheOtherOddSizes() {
        let hidden = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: [hiDPI(1024, 576)],
            current: nil,
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: false
        )
        #expect(!hidden.rows.contains { $0.size == size(1024, 576) })
        #expect(hidden.hiddenRemovedOddCount == 0)
        #expect(hidden.hasOdd)

        let shown = SizeChecklist.make(
            native: acerNative,
            checked: [],
            modes: [hiDPI(1024, 576)],
            current: nil,
            installedPixels: [],
            backingLimit: DisplayProfile.fallbackBackingLimit,
            backingLimitIsMeasured: false,
            showOdd: true
        )
        // The count is every row the link reveals, including the locked one.
        #expect(hidden.hiddenOddCount == shown.rows.count - hidden.rows.count)
        #expect(shown.hiddenOddCount == 0)
        let row = shown.rows.first { $0.size == size(1024, 576) }
        #expect(row?.isLocked == true && row?.isOdd == true)
    }

    @Test func gridStopsAtTheFramebufferLimit() {
        // 16:10 at 2560×1600: a 3000-pixel height limit stops the grid at 2400×1500.
        let tall = SizeChecklist.grid(for: size(2560, 1600), backingLimit: size(6144, 3000))
        #expect(tall.map(\.height).max() == 1500)
        #expect(tall.contains(size(2400, 1500)))

        // A larger limit lets a 4K panel offer sizes the fallback would cut off.
        let fourK = SizeChecklist.grid(for: size(3840, 2160), backingLimit: size(7680, 4320))
        #expect(fourK.contains(size(3200, 1800)) && fourK.contains(size(3840, 2160)))
        let fallback = SizeChecklist.grid(for: size(3840, 2160), backingLimit: DisplayProfile.fallbackBackingLimit)
        #expect(fallback.map(\.width).max() == 3072)
    }
}
