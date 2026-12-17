import Foundation

/// One row of the sharp-sizes list. A nil `mode` means the size is installed by the
/// saved profile but macOS doesn't currently offer it as a sharp desktop mode.
struct SharpSizeRow: Equatable, Identifiable {
    let size: PixelSize
    let mode: DisplayMode?
    let isCurrent: Bool

    var id: PixelSize { size }
}

/// The filtered sharp (HiDPI) desktop-usable size rows offered for a display, plus
/// disabled rows for installed profile sizes that macOS doesn't offer and counts for
/// odd sizes that can be shown or hidden.
struct SharpSizes: Equatable {
    let rows: [SharpSizeRow]
    /// Offered, non-current odd or wrong-shape rows currently left out (`0` when `includeOdd` is true).
    let hiddenOddCount: Int
    /// Whether at least one offered, non-current odd or wrong-shape row can be shown or hidden.
    let hasToggleableOdd: Bool
    /// The mode in use when it isn't sharp (1×), shown above the rows as a warning.
    var unsharpCurrent: DisplayMode? = nil

    static func rows(
        modes: [DisplayMode],
        current: DisplayMode?,
        installedSizes: [PixelSize],
        nativeSize: PixelSize? = nil,
        includeOdd: Bool = false
    ) -> SharpSizes {
        let grouped = Dictionary(grouping: modes.filter { $0.isHiDPI && $0.isUsableForDesktop }, by: \.pointSize)

        var kept: [SharpSizeRow] = []
        var toggleableOddCount = 0

        for (size, candidates) in grouped {
            guard let chosen = preferredMode(from: candidates, current: current) else { continue }
            let isCurrent = current.map { chosen.isSameMode(as: $0) } ?? false
            let row = SharpSizeRow(size: size, mode: chosen, isCurrent: isCurrent)

            guard !isCurrent, let native = nativeSize else {
                kept.append(row)
                continue
            }
            // Wrong-shape sizes hide with the odd ones; their rows are marked "different shape".
            if size.matchesAspectRatio(of: native) && size.scalesEvenly(on: native) {
                kept.append(row)
            } else {
                toggleableOddCount += 1
                if includeOdd { kept.append(row) }
            }
        }

        let offered = Set(grouped.keys)
        for size in Set(installedSizes).subtracting(offered) {
            kept.append(SharpSizeRow(size: size, mode: nil, isCurrent: false))
        }

        kept.sort { ($0.size.width, $0.size.height) < ($1.size.width, $1.size.height) }
        return SharpSizes(
            rows: kept,
            hiddenOddCount: includeOdd ? 0 : toggleableOddCount,
            hasToggleableOdd: toggleableOddCount > 0,
            unsharpCurrent: current.flatMap { $0.isHiDPI ? nil : $0 }
        )
    }

    /// Picks the candidate equal to `current`, else one matching `current`'s whole-Hz rate
    /// (closest exact rate first), else the highest refresh rate.
    private static func preferredMode(from candidates: [DisplayMode], current: DisplayMode?) -> DisplayMode? {
        if let current {
            let matching = candidates.filter { $0.isSameMode(as: current) }
            if let exact = closestRate(to: current.refreshRate, in: matching) {
                return exact
            }
            if current.refreshRate > 0 {
                let sameRate = candidates.filter { $0.roundedRefreshRate == current.roundedRefreshRate }
                if let match = closestRate(to: current.refreshRate, in: sameRate) {
                    return match
                }
            }
        }
        return candidates.max { $0.refreshRate < $1.refreshRate }
    }

    private static func closestRate(to target: Double, in modes: [DisplayMode]) -> DisplayMode? {
        modes.min { lhs, rhs in
            let lhsDiff = abs(lhs.refreshRate - target)
            let rhsDiff = abs(rhs.refreshRate - target)
            return lhsDiff != rhsDiff ? lhsDiff < rhsDiff : lhs.refreshRate > rhs.refreshRate
        }
    }
}
