import Foundation
import Testing
@testable import DPIManager

/// Compared against the independently generated plists in Fixtures/ (see Fixtures.swift).
struct DisplayOverrideTests {

    @Test func dellPresetMatchesFixture() throws {
        let override = DisplayOverride(
            vendorID: 0x10AC,
            productID: 0xA132,
            sizes: try DisplayManager.parseResolutions("3440x1440"),
            nativeSize: PixelSize(width: 3440, height: 1440),
            targetDefaultPPMM: 10.0699301
        )
        #expect(try Fixtures.parse(override.xmlData()) == Fixtures.plist("dell-preset-3440x1440.plist"))
    }

    @Test func dellCustomSizesMatchFixture() throws {
        let override = DisplayOverride(
            vendorID: 0x10AC,
            productID: 0xA132,
            sizes: try DisplayManager.parseResolutions("2560x1080, 2752x1152 2838x1188,2924x1224 3010x1260"),
            targetDefaultPPMM: 10.0699301
        )
        #expect(try Fixtures.parse(override.xmlData()) == Fixtures.plist("dell.plist"))
    }

    @Test func entriesAreBigEndianWidthHeightFlags() {
        let override = DisplayOverride(vendorID: 1, productID: 2, sizes: [PixelSize(width: 1600, height: 900)])
        #expect(override.scaleResolutions == [
            Data([0, 0, 0x0C, 0x80, 0, 0, 0x07, 0x08]),
            Data([0, 0, 0x0C, 0x80, 0, 0, 0x07, 0x08, 0, 0, 0, 0x04, 0, 0x80, 0, 0]),
        ])
        #expect(override.propertyList["DisplayPixelDimensions"] == nil)
    }

    @Test func rejectsInvalidCustomResolution() {
        #expect(throws: (any Error).self) { try DisplayManager.parseResolutions("1920x") }
    }
}

struct SizeFormatTests {
    @Test func pixelSizeRoundTripsAsText() throws {
        #expect(PixelSize("1920x1080") == PixelSize(width: 1920, height: 1080))
        #expect(PixelSize(width: 2580, height: 1080).description == "2580x1080")
        let json = try JSONEncoder().encode([PixelSize(width: 16, height: 9)])
        #expect(String(decoding: json, as: UTF8.self) == #"["16x9"]"#)
    }

    @Test(arguments: ["1920*1080", "1920x", "x1080", "0x1080", "20000x1080", "-1x5"])
    func pixelSizeRejects(_ text: String) { #expect(PixelSize(text) == nil) }

    @Test func variantJSON() throws {
        let v = DisplayOverride.Variant(scale: 2, flags: [0x9, 0x0020_0000])
        let json = String(decoding: try JSONEncoder().encode(v), as: UTF8.self)
        #expect(json.contains(#""0x9""#) && json.contains(#""0x200000""#))
        let plain = try JSONDecoder().decode(DisplayOverride.Variant.self, from: Data(#"{"scale":1}"#.utf8))
        #expect(plain == .init(scale: 1, flags: []))
    }

    @Test func acerRatioSizes() {
        let sizes = PixelSize.aspectRatioSizes(of: PixelSize(width: 1920, height: 1080), minWidth: 1280, maxWidth: nil)
        #expect(sizes.count == 41)
        #expect(sizes.first == PixelSize(width: 1280, height: 720))
        #expect(sizes.last == PixelSize(width: 1920, height: 1080))
    }

    @Test func dellRatioSizes() {
        let sizes = PixelSize.aspectRatioSizes(of: PixelSize(width: 3440, height: 1440), minWidth: 2752, maxWidth: 6144 / 2, step: 2)
        #expect(sizes.map(\.description) == ["2752x1152", "2838x1188", "2924x1224", "3010x1260"])
    }

    @Test func overridePathIsUnpaddedLowercaseHex() {
        let url = DisplayOverride.fileURL(vendorID: 0x472, productID: 0xEAA, root: URL(fileURLWithPath: "/r"))
        #expect(url.path == "/r/DisplayVendorID-472/DisplayProductID-eaa")
    }
}

struct EDIDTests {
    // First block of a Dell U3419W EDID.
    private let dell = Data(hexString: """
        00ffffffffffff0010ac32a14c383932151d0104b55021783eee95a3544c9926\
        0f5054a54b00714f81008180a940d1c0010101010101e77c70a0d0a029503020\
        3a00204f3100001a000000ff00375856513554320a2020202020000000fc0044\
        454c4c205533343139570a20000000fd0030551e5920010a2020202020200188
        """)

    @Test func preferredSizeIsFirstDetailedTiming() throws {
        #expect(try #require(EDID(dell)).preferredSize == PixelSize(width: 3440, height: 1440))
    }

    @Test func preferredSizeMasksBlankingNibbles() throws {
        // CEA-861 1920x1080 timing: the low nibble of byte 4 is horizontal blanking.
        var edid = dell
        edid.replaceSubrange(54..<62, with: [0x02, 0x3A, 0x80, 0x18, 0x71, 0x38, 0x2D, 0x40])
        #expect(try #require(EDID(edid)).preferredSize == PixelSize(width: 1920, height: 1080))
    }

    @Test func displayDescriptorHasNoPreferredSize() throws {
        var edid = dell
        edid.replaceSubrange(54..<56, with: [0, 0])
        let parsed = try #require(EDID(edid))
        #expect(parsed.preferredSize == nil)
        #expect(parsed.vendorID == 0x10AC)
    }

    @Test func idsMatchCoreGraphics() throws {
        let edid = try #require(EDID(dell))
        #expect(edid.vendorID == 0x10AC)
        #expect(edid.productID == 0xA132)
        #expect(edid.serialNumber == 842_610_764)
    }

    @Test func rejectsTruncatedOrInvalidEDID() {
        #expect(EDID(dell.prefix(100)) == nil)
        #expect(EDID(Data(count: 128)) == nil)
    }
}

struct NativeSizeInputTests {
    @Test func emptyFieldsMeanNoNativeSize() throws {
        #expect(try DisplayManager.parseNativeSize(width: " ", height: "") == nil)
    }

    @Test func trimsWhitespaceAndNewlines() throws {
        #expect(try DisplayManager.parseNativeSize(width: "1920\n", height: " 1080") == PixelSize(width: 1920, height: 1080))
    }

    @Test(arguments: [("1920", ""), ("abc", "1080"), ("0", "1080"), ("192000", "1080")])
    func rejectsPartialOrInvalidInput(width: String, height: String) {
        #expect(throws: (any Error).self) { try DisplayManager.parseNativeSize(width: width, height: height) }
    }
}

private extension Data {
    init(hexString: String) {
        let digits = Array(hexString)
        self.init(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! })
    }
}
