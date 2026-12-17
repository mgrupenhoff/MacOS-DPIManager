import CoreGraphics
import Foundation

/// A display mode: its size in points ("looks like"), its backing-store size in pixels and its refresh rate.
struct DisplayMode: Hashable, CustomStringConvertible {
    let pointSize: PixelSize
    let pixelSize: PixelSize
    /// 0 when the mode doesn't report one.
    let refreshRate: Double
    var isNative = false
    var isDefault = false
    var isUsableForDesktop = true
    var ioDisplayModeID: Int32? = nil

    var isHiDPI: Bool { pixelSize.width == 2 * pointSize.width }
    var roundedRefreshRate: Int { Int(refreshRate.rounded()) }

    /// `60 Hz`, or nil when the mode doesn't report a refresh rate.
    var refreshRateText: String? { refreshRate > 0 ? "\(roundedRefreshRate) Hz" : nil }

    /// Same CoreGraphics mode ID when both modes have one; otherwise same looks-like size,
    /// backing pixel size and whole-Hz refresh rate, ignoring flags.
    func isSameMode(as other: DisplayMode) -> Bool {
        if let id = ioDisplayModeID, let otherID = other.ioDisplayModeID {
            return id == otherID
        }
        return hasSameDimensionsAndRate(as: other)
    }

    /// Same looks-like size, backing pixel size and whole-Hz refresh rate, ignoring ID and flags.
    func hasSameDimensionsAndRate(as other: DisplayMode) -> Bool {
        pointSize == other.pointSize
            && pixelSize == other.pixelSize
            && roundedRefreshRate == other.roundedRefreshRate
    }

    /// `1600x900 HiDPI 60 Hz`, `1920x1080 60 Hz`, or just `1920x1080` without a refresh rate.
    var description: String {
        [pointSize.description, isHiDPI ? "HiDPI" : nil, refreshRateText]
            .compactMap { $0 }
            .joined(separator: " ")
    }
}

struct Display: Identifiable, Hashable, DisplayModelIdentified {
    let id: CGDirectDisplayID
    let vendorID: UInt32
    let productID: UInt32
    let name: String
    let nativeSize: PixelSize?
    let isBuiltin: Bool
    /// The display that has the menu bar's origin (CGDisplayIsMain).
    let isMain: Bool
    let currentMode: DisplayMode?
    /// The panel's physical width as reported by the display (CGDisplayScreenSize).
    let physicalWidthMM: Double?
    /// Every mode in the public CoreGraphics list, including duplicate low-resolution ones.
    var modes: [DisplayMode] = []
    var isMirrored = false
    /// The largest backing store the display's framebuffer pipe scales from, as the IORegistry
    /// reports it (`IOMFBMaxSrcPixels`). Nil when it isn't reported, e.g. on Intel Macs.
    var maxBackingSize: PixelSize? = nil

    /// `maxBackingSize`, else `DisplayProfile.fallbackBackingLimit`.
    var backingLimit: PixelSize {
        maxBackingSize ?? DisplayProfile.fallbackBackingLimit
    }

    /// `modes` sorted by looks-like size, then backing pixel size and refresh rate.
    var sortedModes: [DisplayMode] {
        modes.sorted {
            ($0.pointSize.width, $0.pointSize.height, $0.pixelSize.width, $0.pixelSize.height, $0.refreshRate)
                < ($1.pointSize.width, $1.pointSize.height, $1.pixelSize.width, $1.pixelSize.height, $1.refreshRate)
        }
    }
}

/// A display model as CoreGraphics and override files identify it.
protocol DisplayModelIdentified {
    var vendorID: UInt32 { get }
    var productID: UInt32 { get }
}

/// Just the IDs, for code that has no display or profile at hand.
struct DisplayModelID: DisplayModelIdentified, Hashable {
    let vendorID: UInt32
    let productID: UInt32
}

extension DisplayModelIdentified {
    /// The IDs as people read them: `0x472:0xeaa`.
    var modelIDDescription: String { "\(HexValue(vendorID)):\(HexValue(productID))" }

    var modelID: DisplayModelID { DisplayModelID(vendorID: vendorID, productID: productID) }
}
