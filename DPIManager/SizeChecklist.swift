import Foundation

/// One row in the "Add sharp sizes" checklist.
struct SizeChecklistRow: Equatable, Identifiable {
    enum Tag: Equatable {
        case none, ownedByMacOS, availableNow, willBeRemoved
        /// Too large to draw at 2× within the backing limit; `measured` is false for the fallback limit.
        case tooLarge(measured: Bool)
    }

    let size: PixelSize
    let isChecked: Bool
    let isLocked: Bool
    let isOdd: Bool
    let isInUse: Bool
    let tag: Tag

    var id: PixelSize { size }
}

/// Candidate sharp sizes for a display's profile editor, with lock, check and tag state
/// plus hidden-odd counts for the Advanced toggle.
struct SizeChecklist: Equatable {
    let rows: [SizeChecklistRow]
    /// Odd, offered, unchecked, unlocked sizes left out while odd sizes are hidden.
    let hiddenRemovedOddCount: Int
    /// Whether any odd row exists to show or hide (drives showing the Advanced checkbox).
    let hasOdd: Bool
    /// Odd rows left out while odd sizes are hidden, removed or not (`0` when shown).
    var hiddenOddCount = 0

    /// Exact-ratio sizes from half the native width up to the native width, keeping only those
    /// whose 2× backing store fits `backingLimit`.
    static func grid(for native: PixelSize, backingLimit: PixelSize) -> Set<PixelSize> {
        guard native.width > 0, native.height > 0 else { return [] }
        return Set(PixelSize.aspectRatioSizes(of: native, minWidth: native.width / 2, maxWidth: native.width)
            .filter { $0.fitsHiDPI(within: backingLimit) })
    }

    static func make(
        native: PixelSize,
        checked: Set<PixelSize>,
        modes: [DisplayMode],
        current: DisplayMode?,
        installedPixels: Set<PixelSize>?,
        backingLimit: PixelSize,
        backingLimitIsMeasured: Bool,
        showOdd: Bool
    ) -> SizeChecklist {
        let offered = Dictionary(grouping: modes.filter {
            $0.isHiDPI && $0.isUsableForDesktop && $0.pointSize.matchesAspectRatio(of: native)
        }, by: \.pointSize)
        let grid = Self.grid(for: native, backingLimit: backingLimit)
        let universe = grid.union(offered.keys).union(checked)
        let currentSize = current?.isHiDPI == true ? current?.pointSize : nil

        var rows: [SizeChecklistRow] = []
        var hiddenRemovedOddCount = 0
        var hiddenOddCount = 0
        var hasToggleableOdd = false

        for size in universe {
            let isOffered = offered[size] != nil
            let isLocked = installedPixels.map { isOwnedByMacOS(offered[size] ?? [], native: native, installedPixels: $0) } ?? false
            let isChecked = isLocked || checked.contains(size)
            let isOdd = !size.scalesEvenly(on: native) || !size.matchesAspectRatio(of: native)
            let tag: SizeChecklistRow.Tag =
                if isLocked { .ownedByMacOS }
                else if isOffered { isChecked ? .availableNow : .willBeRemoved }
                else if !size.fitsHiDPI(within: backingLimit) { .tooLarge(measured: backingLimitIsMeasured) }
                else { .none }

            // Odd rows the owner chose stay visible; locked ones hide with the rest, since
            // macOS keeps offering them whatever is installed.
            if isOdd && (isLocked || !isChecked) {
                hasToggleableOdd = true
                if !showOdd {
                    hiddenOddCount += 1
                    if tag == .willBeRemoved { hiddenRemovedOddCount += 1 }
                    continue
                }
            }

            rows.append(SizeChecklistRow(
                size: size,
                isChecked: isChecked,
                isLocked: isLocked,
                isOdd: isOdd,
                isInUse: size == currentSize,
                tag: tag
            ))
        }

        rows.sort { ($0.size.width, $0.size.height) < ($1.size.width, $1.size.height) }
        return SizeChecklist(
            rows: rows,
            hiddenRemovedOddCount: hiddenRemovedOddCount,
            hasOdd: hasToggleableOdd,
            hiddenOddCount: hiddenOddCount
        )
    }

    /// A size is macOS's own when one of its modes is drawn on the native pixels, or on pixels no
    /// entry of the installed override provides (macOS builds a mode on each entry's pixels).
    private static func isOwnedByMacOS(_ modes: [DisplayMode], native: PixelSize,
                                       installedPixels: Set<PixelSize>) -> Bool {
        modes.contains { $0.pixelSize == native || !installedPixels.contains($0.pixelSize) }
    }
}
