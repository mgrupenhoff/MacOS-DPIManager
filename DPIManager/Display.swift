import CoreGraphics
import Foundation

/// A display mode: its size in points ("looks like"), its backing-store size in pixels and its refresh rate.
struct DisplayMode: Hashable, CustomStringConvertible {
    let pointSize: PixelSize
    let pixelSize: PixelSize
    /// 0 when the mode doesn't report one.
    let refreshRate: Double

    var isHiDPI: Bool { pixelSize.width == 2 * pointSize.width }

    /// `1600x900 HiDPI 60 Hz`, `1920x1080 60 Hz`, or just `1920x1080` without a refresh rate.
    var description: String { text(size: pointSize.description, rateSeparator: " ") }

    /// The size with "HiDPI" when it is, then the rounded refresh rate unless the mode reports none.
    func text(size: String, rateSeparator: String) -> String {
        let sized = isHiDPI ? "\(size) HiDPI" : size
        return refreshRate > 0 ? "\(sized)\(rateSeparator)\(Int(refreshRate.rounded())) Hz" : sized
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
