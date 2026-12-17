import Foundation

struct Display: Identifiable, Hashable, DisplayModelIdentified {
    let id: String
    let index: Int
    let vendorID: UInt32
    let productID: UInt32
    let name: String
    var isAppleSilicon: Bool
    let nativeSize: PixelSize?
    let isBuiltin: Bool
    let isMain: Bool
    /// The backing-store size of the mode in use.
    let currentMode: PixelSize?
    /// The panel's physical width as reported by the display (CGDisplayScreenSize).
    let physicalWidthMM: Double?

    var description: String {
        "\(name) (\(modelIDDescription))"
    }
}

/// A display model as CoreGraphics and override files identify it.
protocol DisplayModelIdentified {
    var vendorID: UInt32 { get }
    var productID: UInt32 { get }
}

extension DisplayModelIdentified {
    /// The IDs as people read them: `0x472:0xeaa`.
    var modelIDDescription: String { "\(HexValue(vendorID)):\(HexValue(productID))" }
}
