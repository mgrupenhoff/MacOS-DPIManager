import Testing
@testable import DPIManager

struct SharpSizesTests {
    private func size(_ width: UInt32, _ height: UInt32) -> PixelSize {
        PixelSize(width: width, height: height)
    }

    private func hiDPI(_ width: UInt32, _ height: UInt32, rate: Double = 60,
                       usable: Bool = true, isDefault: Bool = false, id: Int32? = nil) -> DisplayMode {
        DisplayMode(pointSize: size(width, height),
                    pixelSize: size(width * 2, height * 2),
                    refreshRate: rate,
                    isDefault: isDefault,
                    isUsableForDesktop: usable,
                    ioDisplayModeID: id)
    }

    private func oneX(_ width: UInt32, _ height: UInt32, rate: Double = 60,
                      usable: Bool = true, id: Int32? = nil) -> DisplayMode {
        DisplayMode(pointSize: size(width, height),
                    pixelSize: size(width, height),
                    refreshRate: rate,
                    isUsableForDesktop: usable,
                    ioDisplayModeID: id)
    }

    @Test func keepsSharpDesktopModesOnePerSize() {
        let mode1280 = hiDPI(1280, 720)
        let mode1600_50 = hiDPI(1600, 900, rate: 50)
        let mode1600_60 = hiDPI(1600, 900, rate: 60)
        let mode1680 = hiDPI(1680, 945)
        let modes = [
            mode1680,
            oneX(1920, 1080),
            oneX(1600, 900),
            hiDPI(1920, 1080, usable: false),
            mode1600_50,
            mode1280,
            mode1600_60,
        ]

        let result = SharpSizes.rows(modes: modes, current: nil, installedSizes: [])
        #expect(result.rows == [
            SharpSizeRow(size: size(1280, 720), mode: mode1280, isCurrent: false),
            SharpSizeRow(size: size(1600, 900), mode: mode1600_60, isCurrent: false),
            SharpSizeRow(size: size(1680, 945), mode: mode1680, isCurrent: false),
        ])
        #expect(result.hiddenOddCount == 0 && !result.hasToggleableOdd)
    }

    @Test func prefersCurrentRefreshRateElseHighest() {
        let mode1280_60 = hiDPI(1280, 720, rate: 60)
        let mode1280_75 = hiDPI(1280, 720, rate: 75)
        let mode1440_50 = hiDPI(1440, 810, rate: 50)
        let mode1440_60 = hiDPI(1440, 810, rate: 60)
        let mode1600_50 = hiDPI(1600, 900, rate: 50)
        let mode1600_60 = hiDPI(1600, 900, rate: 60)

        let result = SharpSizes.rows(
            modes: [mode1600_60, mode1600_50, mode1440_60, mode1440_50, mode1280_60, mode1280_75],
            current: mode1600_50,
            installedSizes: []
        )
        #expect(result.rows == [
            SharpSizeRow(size: size(1280, 720), mode: mode1280_75, isCurrent: false),
            SharpSizeRow(size: size(1440, 810), mode: mode1440_50, isCurrent: false),
            SharpSizeRow(size: size(1600, 900), mode: mode1600_50, isCurrent: true),
        ])
    }

    @Test func marksTheCurrentMode() {
        let mode1440 = hiDPI(1440, 810, rate: 60)
        let mode1600 = hiDPI(1600, 900, rate: 60, isDefault: true)
        let nativeOneX = oneX(1920, 1080, rate: 60)
        let modes = [mode1440, mode1600, nativeOneX]

        // Same looks-like size, pixel size and rounded rate, ignoring flags.
        let currentMatching = hiDPI(1600, 900, rate: 59.94, isDefault: false)
        #expect(SharpSizes.rows(modes: modes, current: currentMatching, installedSizes: []).rows == [
            SharpSizeRow(size: size(1440, 810), mode: mode1440, isCurrent: false),
            SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: true),
        ])

        // When the current mode is 1×, no row is current.
        #expect(SharpSizes.rows(modes: modes, current: nativeOneX, installedSizes: []).rows == [
            SharpSizeRow(size: size(1440, 810), mode: mode1440, isCurrent: false),
            SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: false),
        ])
    }

    @Test func installedSizesMacOSDoesNotOfferAreDisabledRows() {
        let mode1440 = hiDPI(1440, 810, rate: 60)
        let mode1680 = hiDPI(1680, 945, rate: 75)
        let result = SharpSizes.rows(
            modes: [mode1440, mode1680],
            current: mode1440,
            installedSizes: [size(1680, 945), size(1920, 1080), size(1280, 720)]
        )
        #expect(result.rows == [
            SharpSizeRow(size: size(1280, 720), mode: nil, isCurrent: false),
            SharpSizeRow(size: size(1440, 810), mode: mode1440, isCurrent: true),
            SharpSizeRow(size: size(1680, 945), mode: mode1680, isCurrent: false),
            SharpSizeRow(size: size(1920, 1080), mode: nil, isCurrent: false),
        ])
    }

    @Test func noModesNoInstalledSizesIsEmpty() {
        let result = SharpSizes.rows(modes: [], current: nil, installedSizes: [])
        #expect(result.rows.isEmpty && result.hiddenOddCount == 0 && !result.hasToggleableOdd)
    }

    @Test func prefersExactCurrentModeOverHigherFractionalRateAndByID() {
        let mode5994 = hiDPI(1600, 900, rate: 59.94)
        let mode60 = hiDPI(1600, 900, rate: 60.0)
        let other5994 = hiDPI(1440, 810, rate: 59.94)
        let other60 = hiDPI(1440, 810, rate: 60.0)

        // Without IDs: current 59.94 Hz picks 59.94 Hz rather than 60.00 Hz.
        let rowsAt5994 = SharpSizes.rows(
            modes: [mode60, mode5994, other60, other5994],
            current: mode5994,
            installedSizes: []
        )
        #expect(rowsAt5994.rows == [
            SharpSizeRow(size: size(1440, 810), mode: other5994, isCurrent: false),
            SharpSizeRow(size: size(1600, 900), mode: mode5994, isCurrent: true),
        ])

        // Without IDs: current 60.00 Hz picks 60.00 Hz.
        let rowsAt60 = SharpSizes.rows(
            modes: [mode5994, mode60],
            current: mode60,
            installedSizes: []
        )
        #expect(rowsAt60.rows == [
            SharpSizeRow(size: size(1600, 900), mode: mode60, isCurrent: true),
        ])

        // With IDs: picks the candidate whose ioDisplayModeID matches current even at the same rate.
        let firstID = hiDPI(1600, 900, rate: 60, id: 10)
        let secondID = hiDPI(1600, 900, rate: 60, id: 11)
        let idRows = SharpSizes.rows(modes: [firstID, secondID], current: secondID, installedSizes: [])
        #expect(idRows.rows == [
            SharpSizeRow(size: size(1600, 900), mode: secondID, isCurrent: true),
        ])
    }

    @Test func wrongShapeSizesHideWithOddOnesAndNearMatchesCountAsTheirShape() {
        let native1080 = size(1920, 1080)
        let mode800 = hiDPI(800, 600)      // 4:3, 25% off
        let mode840 = hiDPI(840, 525)      // 16:10, 10% off
        let mode1366 = hiDPI(1366, 768)    // near-16:9 (~0.05% off), odd on 1080p
        let mode1440Near = hiDPI(1440, 808) // near-16:9 (~0.25% off), even on 1080p
        let mode1600 = hiDPI(1600, 900)    // exact 16:9, even
        let modeOver = hiDPI(1600, 912)    // 1.32% off (> 1%)
        let modeUnder = hiDPI(1600, 908)   // 0.88% off (<= 1%), odd on 1080p
        let modes = [mode800, mode840, mode1366, mode1440Near, mode1600, modeOver, modeUnder]

        let hiddenOdd = SharpSizes.rows(modes: modes, current: nil, installedSizes: [], nativeSize: native1080)
        #expect(hiddenOdd.rows == [
            SharpSizeRow(size: size(1440, 808), mode: mode1440Near, isCurrent: false),
            SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: false),
        ])
        // Odd (1366×768, 1600×908) and wrong-shape (800×600, 840×525, 1600×912) sizes are hidden together.
        #expect(hiddenOdd.hiddenOddCount == 5 && hiddenOdd.hasToggleableOdd)

        let withOdd = SharpSizes.rows(modes: modes, current: nil, installedSizes: [],
                                      nativeSize: native1080, includeOdd: true)
        #expect(withOdd.rows == [
            SharpSizeRow(size: size(800, 600), mode: mode800, isCurrent: false),
            SharpSizeRow(size: size(840, 525), mode: mode840, isCurrent: false),
            SharpSizeRow(size: size(1366, 768), mode: mode1366, isCurrent: false),
            SharpSizeRow(size: size(1440, 808), mode: mode1440Near, isCurrent: false),
            SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: false),
            SharpSizeRow(size: size(1600, 908), mode: modeUnder, isCurrent: false),
            SharpSizeRow(size: size(1600, 912), mode: modeOver, isCurrent: false),
        ])
        #expect(withOdd.hiddenOddCount == 0 && withOdd.hasToggleableOdd)

        // Unknown native size keeps every sharp desktop mode and hides nothing.
        let unknownNative = SharpSizes.rows(modes: [mode800, mode840, mode1366, mode1600],
                                            current: nil, installedSizes: [], nativeSize: nil)
        #expect(unknownNative.rows.map(\.size) == [size(800, 600), size(840, 525), size(1366, 768), size(1600, 900)])
        #expect(unknownNative.hiddenOddCount == 0 && !unknownNative.hasToggleableOdd)
    }

    @Test func oddFilterHidesOddSizesAndCountsThem() {
        let native1080 = size(1920, 1080)
        let mode1280 = hiDPI(1280, 720)  // even
        let mode1296 = hiDPI(1296, 729)  // odd
        let mode1536 = hiDPI(1536, 864)  // odd
        let mode1600 = hiDPI(1600, 900)  // even
        let modes = [mode1280, mode1296, mode1536, mode1600]

        let filtered = SharpSizes.rows(modes: modes, current: mode1600, installedSizes: [], nativeSize: native1080)
        #expect(filtered.rows == [
            SharpSizeRow(size: size(1280, 720), mode: mode1280, isCurrent: false),
            SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: true),
        ])
        #expect(filtered.hiddenOddCount == 2 && filtered.hasToggleableOdd)

        let expanded = SharpSizes.rows(modes: modes, current: mode1600, installedSizes: [],
                                       nativeSize: native1080, includeOdd: true)
        #expect(expanded.rows == [
            SharpSizeRow(size: size(1280, 720), mode: mode1280, isCurrent: false),
            SharpSizeRow(size: size(1296, 729), mode: mode1296, isCurrent: false),
            SharpSizeRow(size: size(1536, 864), mode: mode1536, isCurrent: false),
            SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: true),
        ])
        #expect(expanded.hiddenOddCount == 0 && expanded.hasToggleableOdd)

        // With only even sizes, there is nothing to toggle.
        let evenOnly = SharpSizes.rows(modes: [mode1280, mode1600], current: mode1600,
                                       installedSizes: [], nativeSize: native1080)
        #expect(evenOnly.hiddenOddCount == 0 && !evenOnly.hasToggleableOdd)
    }

    @Test func currentAndDisabledRowsAreAlwaysKept() {
        let native1080 = size(1920, 1080)
        let mode800 = hiDPI(800, 600)    // wrong shape
        let mode1296 = hiDPI(1296, 729)  // odd
        let mode1536 = hiDPI(1536, 864)  // odd
        let mode1600 = hiDPI(1600, 900)  // even

        // Current wrong-shape mode stays visible and doesn't count as odd.
        let wrongShapeCurrent = SharpSizes.rows(modes: [mode800, mode1600], current: mode800,
                                                installedSizes: [], nativeSize: native1080)
        #expect(wrongShapeCurrent.rows == [
            SharpSizeRow(size: size(800, 600), mode: mode800, isCurrent: true),
            SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: false),
        ])
        #expect(wrongShapeCurrent.hiddenOddCount == 0 && !wrongShapeCurrent.hasToggleableOdd)

        // Current odd mode stays visible and isn't counted among hidden odd rows.
        let onlyOddIsCurrent = SharpSizes.rows(modes: [mode1296, mode1600], current: mode1296,
                                               installedSizes: [], nativeSize: native1080)
        #expect(onlyOddIsCurrent.rows == [
            SharpSizeRow(size: size(1296, 729), mode: mode1296, isCurrent: true),
            SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: false),
        ])
        #expect(onlyOddIsCurrent.hiddenOddCount == 0 && !onlyOddIsCurrent.hasToggleableOdd)

        let oneOtherOdd = SharpSizes.rows(modes: [mode1296, mode1536, mode1600], current: mode1296,
                                          installedSizes: [], nativeSize: native1080)
        #expect(oneOtherOdd.rows == [
            SharpSizeRow(size: size(1296, 729), mode: mode1296, isCurrent: true),
            SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: false),
        ])
        #expect(oneOtherOdd.hiddenOddCount == 1 && oneOtherOdd.hasToggleableOdd)

        // Disabled installed rows (odd or wrong-shape) stay visible without adding to hiddenOddCount,
        // while an offered installed odd size stays hidden under the odd filter rather than becoming disabled.
        let withDisabled = SharpSizes.rows(
            modes: [mode1296, mode1600],
            current: mode1600,
            installedSizes: [size(1296, 729), size(1536, 864), size(1600, 1000)],
            nativeSize: native1080
        )
        #expect(withDisabled.rows == [
            SharpSizeRow(size: size(1536, 864), mode: nil, isCurrent: false),
            SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: true),
            SharpSizeRow(size: size(1600, 1000), mode: nil, isCurrent: false),
        ])
        #expect(withDisabled.hiddenOddCount == 1 && withDisabled.hasToggleableOdd)
    }

    @Test func setModeMatchingPrefersIDThenUsabilityAndClosestRefreshRate() {
        let unusable60 = hiDPI(1600, 900, rate: 60.0, usable: false, id: 1)
        let usable5994 = hiDPI(1600, 900, rate: 59.94, usable: true, id: 2)
        let usable60 = hiDPI(1600, 900, rate: 60.0, usable: true, id: 3)
        let secondUsable60 = hiDPI(1600, 900, rate: 60.0, usable: true, id: 4)
        let candidates = [unusable60, usable5994, usable60, secondUsable60]

        // Exact ioDisplayModeID wins over earlier modes with the same dimensions and rate.
        #expect(DisplayManager.matchingModeIndex(for: secondUsable60, in: candidates) == 3)
        #expect(DisplayManager.matchingModeIndex(for: usable5994, in: candidates) == 1)

        // Without an ID (or with a stale ID), matches isUsableForDesktop and closest refresh rate.
        let target60 = hiDPI(1600, 900, rate: 60.0, usable: true)
        let target5994 = hiDPI(1600, 900, rate: 59.94, usable: true)
        let targetUnusable = hiDPI(1600, 900, rate: 60.0, usable: false)
        let staleID60 = hiDPI(1600, 900, rate: 60.0, usable: true, id: 99)

        #expect(DisplayManager.matchingModeIndex(for: target60, in: candidates) == 2)
        #expect(DisplayManager.matchingModeIndex(for: target5994, in: candidates) == 1)
        #expect(DisplayManager.matchingModeIndex(for: targetUnusable, in: candidates) == 0)
        #expect(DisplayManager.matchingModeIndex(for: staleID60, in: candidates) == 2)

        // Does not cross isUsableForDesktop when only the other usability is available.
        #expect(DisplayManager.matchingModeIndex(for: target60, in: [unusable60]) == nil)
    }

    @Test func unsharpCurrentModeIsReported() {
        let native1080 = size(1920, 1080)
        let lowRes = oneX(1680, 1050)
        let mode1600 = hiDPI(1600, 900)
        let list = SharpSizes.rows(modes: [lowRes, mode1600], current: lowRes, installedSizes: [], nativeSize: native1080)
        #expect(list.unsharpCurrent == lowRes)
        #expect(list.rows == [SharpSizeRow(size: size(1600, 900), mode: mode1600, isCurrent: false)])

        let sharp = SharpSizes.rows(modes: [lowRes, mode1600], current: mode1600, installedSizes: [], nativeSize: native1080)
        #expect(sharp.unsharpCurrent == nil)
    }

    @Test func unsharpNextStepMatchesWhatTheListOffers() {
        let native1080 = size(1920, 1080)
        let lowRes = oneX(1680, 1050)
        func list(_ modes: [DisplayMode], installed: [PixelSize] = []) -> SharpSizes {
            SharpSizes.rows(modes: [lowRes] + modes, current: lowRes, installedSizes: installed, nativeSize: native1080)
        }
        #expect(list([hiDPI(1600, 900)]).unsharpNextStep(isBuiltin: false) == "Pick a sharp size below.")
        #expect(list([hiDPI(1296, 729)]).unsharpNextStep(isBuiltin: false) == "Show odd sizes below to pick one.")
        // A disabled installed row isn't something to pick.
        #expect(list([], installed: [size(1920, 1080)]).unsharpNextStep(isBuiltin: false)
                == "Add sharp sizes below and install them.")
        #expect(list([]).unsharpNextStep(isBuiltin: true) == nil)
    }
}
