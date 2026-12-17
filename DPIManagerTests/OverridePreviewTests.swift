import Foundation
import Testing
@testable import DPIManager

struct OverridePreviewTests {
    private static let acerNative = PixelSize(width: 1920, height: 1080)

    private static func profile(sizes: [PixelSize], variants: [DisplayOverride.Variant]? = nil,
                                ppmm: Double? = nil, nativeSize: PixelSize? = acerNative) -> DisplayProfile {
        DisplayProfile(vendorID: 0x472, productID: 0xEAA, nativeSize: nativeSize,
                       sizes: .init(extra: sizes), variants: variants, targetDefaultPPMM: ppmm)
    }

    private static func size(_ width: UInt32, _ height: UInt32) -> PixelSize { PixelSize(width: width, height: height) }

    private static func acerFixture() throws -> DisplayProfile {
        try #require(ProfileConfig.load(from: Fixtures.url("config.json")).profile(vendorID: 0x472, productID: 0xEAA))
    }

    /// An Acer step-2 profile (including odd sizes): 21 sizes from 1280 to 1920 pixels wide, every second 16:9 size.
    private static func acerDefault(ppmm: Double? = nil) -> DisplayProfile {
        DisplayProfile(vendorID: 0x472, productID: 0xEAA, nativeSize: acerNative,
                       sizes: .init(aspectRatio: .init(minWidth: 1280, maxWidth: 1920, step: 2)),
                       targetDefaultPPMM: ppmm)
    }

    private static func installed(_ installed: DisplayProfile, draft: DisplayProfile,
                                  hiDPI: Bool? = true, nativeSize: PixelSize? = acerNative) throws -> OverridePreview {
        let root = try TempRoot()
        try root.install(installed.fileContents(), for: installed)
        return try OverridePreview.make(draft: draft, nativeSize: nativeSize, root: root.url, displayResolutionEnabled: hiDPI)
    }

    @Test func notInstalled() throws {
        let root = try TempRoot()
        let preview = try OverridePreview.make(draft: Self.acerDefault(), nativeSize: Self.acerNative,
                                               root: root.url, displayResolutionEnabled: true)
        #expect(preview == OverridePreview(summary: "Will create an override with 21 sizes", groups: []))
        #expect(preview.plainText == "Will create an override with 21 sizes")

        let off = try OverridePreview.make(draft: Self.acerDefault(), nativeSize: Self.acerNative,
                                           root: root.url, displayResolutionEnabled: nil)
        #expect(off.summary == "Will create an override with 21 sizes and turn on HiDPI support")
    }

    @Test func identical() throws {
        let profile = Self.acerDefault()
        let preview = try Self.installed(profile, draft: profile)
        #expect(preview == OverridePreview(summary: "Up to date", groups: []))
        #expect(preview.plainText == "Up to date")
    }

    @Test func acerDefaultAgainstInstalledAcerPlist() throws {
        let root = try TempRoot()
        let draft = Self.acerDefault(ppmm: 9.3)
        try root.install(Data(contentsOf: Fixtures.url("acer.plist")), for: draft)

        let preview = try OverridePreview.make(draft: draft, nativeSize: Self.acerNative,
                                               root: root.url, displayResolutionEnabled: true)

        #expect(preview.summary == "Will remove 20 sizes, change 21 sizes, and change 1 other setting")
        #expect(preview.groups.map(\.title) == ["Removed sizes (20)", "Changed sizes (21)", "Other settings (1)"])

        let removed = preview.groups[0]
        #expect(removed.lines.count == 20)
        #expect(removed.lines.first == "1296×729 · 1.48 px/pt · odd")
        #expect(removed.lines.contains("1680×945 · 1.14 px/pt"))
        #expect(removed.lines.last == "1904×1071 · 1.01 px/pt · odd")

        let changed = preview.groups[1]
        #expect(Array(changed.lines.prefix(4)) == [
            "21 sizes from 1280×720 to 1920×1080 each lose:",
            "  − 1× (same size, not sharp)",
            "  − 2× with flags 0x9 0x200000",
            "The 21 sizes:",
        ])
        let changedSizeLines = Array(changed.lines.dropFirst(4))
        #expect(changedSizeLines.count == 21)
        #expect(changedSizeLines.first == "  1280×720 · 1.50 px/pt")
        #expect(changedSizeLines.contains("  1600×900 · 1.20 px/pt"))
        #expect(changedSizeLines.last == "  1920×1080 · 1.00 px/pt")

        let other = preview.groups[2]
        #expect(other.lines == ["target-default-ppmm: nil -> 9.3"])
    }

    @Test func oldAppFileAgainstAcerFixture() throws {
        let old = Self.profile(sizes: [Self.size(1600, 900)], variants: DisplayOverride.defaultVariants, ppmm: 10.07)
        let preview = try Self.installed(old, draft: Self.acerFixture())
        #expect(preview.summary == "Will add 40 sizes, change 1 size, and change 1 other setting")
        #expect(preview.groups.map(\.title) == ["Added sizes (40)", "Changed sizes (1)", "Other settings (1)"])
        #expect(preview.groups[0].lines.count == 40)
        #expect(preview.groups[0].lines.first == "1280×720 · 1.50 px/pt")
        #expect(preview.groups[1].lines == [
            "1600×900 loses:",
            "  − 2× with flags 0x4 0x800000",
            "and gains:",
            "  + 1× (same size, not sharp)",
            "  + 2× with flags 0x9 0x200000",
            "Size:",
            "  1600×900 · 1.20 px/pt",
        ])
        #expect(preview.groups[2].lines == ["target-default-ppmm: 10.07 -> nil"])
    }

    @Test func removedSizesIgnoreOneXEntries() throws {
        let installed = try Self.acerFixture()
        var draft = installed
        draft.sizes = .init(extra: [Self.size(1600, 900)])
        let preview = try Self.installed(installed, draft: draft)
        #expect(preview.summary == "Will remove 40 sizes")
        #expect(preview.groups.map(\.title) == ["Removed sizes (40)"])
        #expect(preview.groups[0].lines.count == 40)
        #expect(preview.groups[0].lines.first == "1280×720 · 1.50 px/pt")
    }

    @Test func addAndRemove() throws {
        let installed = Self.profile(sizes: [Self.size(1600, 900), Self.size(1280, 720)])
        let draft = Self.profile(sizes: [Self.size(1600, 900), Self.size(1366, 768)])
        let preview = try Self.installed(installed, draft: draft)
        #expect(preview.summary == "Will add 1 size, remove 1")
        #expect(preview.groups == [
            .init(title: "Added sizes (1)", lines: ["1366×768 · 1.41 px/pt · odd"]),
            .init(title: "Removed sizes (1)", lines: ["1280×720 · 1.50 px/pt"]),
        ])
    }

    @Test func addManyAndRemoveOne() throws {
        let sizes = (0..<21).map { Self.size(1280 + 16 * UInt32($0), 720 + 9 * UInt32($0)) }
        let installed = Self.profile(sizes: Array(sizes.dropFirst(20)) + [Self.size(1024, 576)])
        let draft = Self.profile(sizes: Array(sizes.dropLast(1)) + [sizes[20]])
        let preview = try Self.installed(installed, draft: draft)
        #expect(preview.summary == "Will add 20 sizes, remove 1")
        #expect(preview.groups.map(\.title) == ["Added sizes (20)", "Removed sizes (1)"])
        #expect(preview.groups[0].lines.first == "1280×720 · 1.50 px/pt")
        #expect(preview.groups[1].lines == ["1024×576 · 1.88 px/pt · odd"])
    }

    @Test func multipleChangedSizeGroups() throws {
        let oneX = DisplayOverride.Variant(scale: 1, flags: [])
        let twoX = DisplayOverride.Variant(scale: 2, flags: [])
        let legacy = DisplayOverride.Variant(scale: 2, flags: [0x4, 0x800000])
        let flagged = DisplayOverride.Variant(scale: 2, flags: [0x9, 0x200000])

        let entries: [Data] = [
            DisplayOverride.scaleResolutionEntry(size: Self.size(1280, 720), variant: oneX),
            DisplayOverride.scaleResolutionEntry(size: Self.size(1280, 720), variant: twoX),
            DisplayOverride.scaleResolutionEntry(size: Self.size(1440, 810), variant: oneX),
            DisplayOverride.scaleResolutionEntry(size: Self.size(1440, 810), variant: twoX),
            DisplayOverride.scaleResolutionEntry(size: Self.size(1600, 900), variant: twoX),
            DisplayOverride.scaleResolutionEntry(size: Self.size(1600, 900), variant: legacy),
        ]
        let draft = Self.profile(sizes: [Self.size(1280, 720), Self.size(1440, 810), Self.size(1600, 900)],
                                 variants: [twoX, flagged])
        var plist = try draft.override().propertyList
        plist["scale-resolutions"] = entries
        let root = try TempRoot()
        try root.install(PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), for: draft)

        let preview = try OverridePreview.make(draft: draft, nativeSize: Self.acerNative,
                                               root: root.url, displayResolutionEnabled: true)
        #expect(preview.summary == "Will change 3 sizes")
        #expect(preview.groups == [
            .init(title: "Changed sizes (3)", lines: [
                "2 sizes from 1280×720 to 1440×810 each lose:",
                "  − 1× (same size, not sharp)",
                "and gain:",
                "  + 2× with flags 0x9 0x200000",
                "The 2 sizes:",
                "  1280×720 · 1.50 px/pt",
                "  1440×810 · 1.33 px/pt",
                "1600×900 loses:",
                "  − 2× with flags 0x4 0x800000",
                "and gains:",
                "  + 2× with flags 0x9 0x200000",
                "Size:",
                "  1600×900 · 1.20 px/pt",
            ]),
        ])
    }

    @Test func unknownNativeSizeListsBareSizes() throws {
        let installed = Self.profile(sizes: [Self.size(1280, 720), Self.size(1600, 900)], nativeSize: nil)
        let draft = Self.profile(sizes: [Self.size(1366, 768), Self.size(1600, 900)],
                                 variants: [.init(scale: 2, flags: [0x9])], nativeSize: nil)
        let preview = try Self.installed(installed, draft: draft, nativeSize: nil)
        #expect(preview.summary == "Will add 1 size, remove 1, and change 1 size")
        #expect(preview.groups == [
            .init(title: "Added sizes (1)", lines: ["1366×768"]),
            .init(title: "Removed sizes (1)", lines: ["1280×720"]),
            .init(title: "Changed sizes (1)", lines: [
                "1600×900 loses:",
                "  − 2× (sharp)",
                "and gains:",
                "  + 2× with flags 0x9",
                "Size:",
                "  1600×900",
            ]),
        ])
    }

    @Test func plainTextCombinesSummaryAndGroups() throws {
        let installed = Self.profile(sizes: [Self.size(1280, 720), Self.size(1600, 900)], ppmm: 6.45)
        let draft = Self.profile(sizes: [Self.size(1366, 768), Self.size(1600, 900)],
                                 variants: [.init(scale: 2, flags: [0x9])], ppmm: 6.46)
        let preview = try Self.installed(installed, draft: draft)
        #expect(preview.plainText == """
            Will add 1 size, remove 1, change 1 size, and change 1 other setting

            Added sizes (1)
            1366×768 · 1.41 px/pt · odd

            Removed sizes (1)
            1280×720 · 1.50 px/pt

            Changed sizes (1)
            1600×900 loses:
              − 2× (sharp)
            and gains:
              + 2× with flags 0x9
            Size:
              1600×900 · 1.20 px/pt

            Other settings (1)
            target-default-ppmm: 6.45 -> 6.46
            """)
    }

    @Test func malformedEntryThrows() throws {
        let profile = Self.acerDefault()
        var plist = try profile.override().propertyList
        plist["scale-resolutions"] = [Data([0, 0, 0, 1, 0, 0])]
        let root = try TempRoot()
        try root.install(PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0), for: profile)
        #expect(throws: (any Error).self) {
            try OverridePreview.make(draft: profile, nativeSize: Self.acerNative, root: root.url, displayResolutionEnabled: true)
        }
    }

    @Test func addChangeAndTurnOnHiDPI() throws {
        let installed = Self.profile(sizes: [Self.size(1600, 900)], ppmm: 6.45)
        let draft = Self.profile(sizes: [Self.size(1600, 900), Self.size(1280, 720)], ppmm: 6.46)
        let preview = try Self.installed(installed, draft: draft, hiDPI: nil)
        #expect(preview.summary == "Will add 1 size, change 1 other setting, and turn on HiDPI support")
        #expect(preview.groups == [
            .init(title: "Added sizes (1)", lines: ["1280×720 · 1.50 px/pt"]),
            .init(title: "Other settings (1)", lines: ["target-default-ppmm: 6.45 -> 6.46"]),
        ])
    }

    @Test func flagOnlyChangeChangesASize() throws {
        let installed = Self.profile(sizes: [Self.size(1600, 900)])
        let draft = Self.profile(sizes: [Self.size(1600, 900)], variants: [.init(scale: 2, flags: [0x9])])
        let preview = try Self.installed(installed, draft: draft)
        #expect(preview.summary == "Will change 1 size")
        #expect(preview.groups == [
            .init(title: "Changed sizes (1)", lines: [
                "1600×900 loses:",
                "  − 2× (sharp)",
                "and gains:",
                "  + 2× with flags 0x9",
                "Size:",
                "  1600×900 · 1.20 px/pt",
            ]),
        ])
    }

    @Test func upToDateFileWithHiDPIOff() throws {
        let profile = Self.acerDefault()
        let preview = try Self.installed(profile, draft: profile, hiDPI: false)
        #expect(preview == OverridePreview(summary: "Will turn on HiDPI support", groups: []))
    }

    @Test func rawProfile() throws {
        let raw = DisplayProfile(vendorID: 0x472, productID: 0xEAA, raw: "<plist version=\"1.0\"><dict/></plist>")
        let other = DisplayProfile(vendorID: 0x472, productID: 0xEAA, raw: "<plist version=\"1.0\"><array/></plist>")
        let root = try TempRoot()
        #expect(try OverridePreview.make(draft: raw, nativeSize: nil, root: root.url, displayResolutionEnabled: true).summary
                == "Will create the override file")
        #expect(try Self.installed(raw, draft: raw, nativeSize: nil) == OverridePreview(summary: "Up to date", groups: []))
        let replaced = try Self.installed(other, draft: raw, hiDPI: nil, nativeSize: nil)
        #expect(replaced == OverridePreview(summary: "Will replace the override file and turn on HiDPI support", groups: [
            .init(title: "Changes", lines: ["contents differ (verbatim file; compare by hand)"]),
        ]))
    }

    @Test func unparseableInstalledFileThrows() throws {
        let profile = Self.acerDefault()
        let root = try TempRoot()
        try root.install(Data("<plist".utf8), for: profile)
        #expect(throws: (any Error).self) {
            try OverridePreview.make(draft: profile, nativeSize: Self.acerNative, root: root.url, displayResolutionEnabled: true)
        }
    }

    @Test func acerFixtureWithHalfNativeInstalledIdenticallyIsUpToDate() throws {
        var profile = try Self.acerFixture()
        profile.sizes?.aspectRatio?.minWidth = 960
        let preview = try Self.installed(profile, draft: profile)
        #expect(preview == OverridePreview(summary: "Up to date", groups: []))
    }

    @Test func invalidRawProfileThrowsEvenWhenNotInstalled() throws {
        let mixed = DisplayProfile(vendorID: 0x472, productID: 0xEAA,
                                   sizes: .init(extra: [Self.size(1600, 900)]),
                                   raw: "<plist version=\"1.0\"><dict/></plist>")
        let root = try TempRoot()
        let error = try #require(throws: ProfileError.self) {
            try OverridePreview.make(draft: mixed, nativeSize: nil, root: root.url, displayResolutionEnabled: true)
        }
        guard case .rawWithGeneratedFields = error else { Issue.record("wrong error \(error)"); return }
    }

    @Test func evenOnlyPreviewMatchesOverrideOutput() throws {
        let installed = Self.acerDefault()
        var draft = installed
        draft.sizes?.aspectRatio?.evenOnly = true
        let preview = try Self.installed(installed, draft: draft)
        // The step-2 fixture has 21 sizes (4 even: 1280, 1440, 1600, 1920; 17 odd).
        // evenOnly ignores step 2, so 1680x945 is added and the 17 odd sizes are removed.
        #expect(preview.summary == "Will add 1 size, remove 17")
        #expect(preview.groups == [
            .init(title: "Added sizes (1)", lines: ["1680×945 · 1.14 px/pt"]),
            .init(title: "Removed sizes (17)", lines: try installed.resolvedSizes()
                .filter { !$0.scalesEvenly(on: Self.acerNative) }
                .map { $0.displayText(native: Self.acerNative) }),
        ])
    }

    @Test func entryPixelSizesOfInstalledFile() throws {
        let oneX = DisplayOverride.Variant(scale: 1, flags: [])
        let twoX = DisplayOverride.Variant(scale: 2, flags: [])
        let flagged = DisplayOverride.Variant(scale: 2, flags: [0x9, 0x200000])
        let plist: [String: Any] = [
            "DisplayVendorID": 0x472,
            "DisplayProductID": 0xEAA,
            "scale-resolutions": [
                DisplayOverride.scaleResolutionEntry(size: Self.size(1280, 720), variant: twoX),
                DisplayOverride.scaleResolutionEntry(size: Self.size(1280, 720), variant: oneX),
                DisplayOverride.scaleResolutionEntry(size: Self.size(1920, 1080), variant: flagged),
                DisplayOverride.scaleResolutionEntry(size: Self.size(1279, 719), variant: oneX),
            ],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        #expect(try DisplayOverride.entryPixelSizes(inFile: data) == [
            Self.size(2560, 1440), Self.size(1280, 720), Self.size(3840, 2160), Self.size(1279, 719),
        ])
    }

    @Test func entryPixelSizesOfFileWithoutScaleResolutions() throws {
        let plist: [String: Any] = [
            "DisplayVendorID": 0x10AC,
            "DisplayProductID": 0xA132,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        #expect(try DisplayOverride.entryPixelSizes(inFile: data) == [])
    }

    @Test func entryPixelSizesOfMalformedEntry() throws {
        let badEntry: [String: Any] = ["scale-resolutions": [Data([0, 0, 0, 1, 0, 0])]]
        let badEntryData = try PropertyListSerialization.data(fromPropertyList: badEntry, format: .xml, options: 0)
        #expect(throws: (any Error).self) {
            try DisplayOverride.entryPixelSizes(inFile: badEntryData)
        }
        #expect(throws: (any Error).self) {
            try DisplayOverride.entryPixelSizes(inFile: Data("<plist".utf8))
        }
        #expect(throws: (any Error).self) {
            try DisplayOverride.entryPixelSizes(inFile: Data("<plist version=\"1.0\"><array/></plist>".utf8))
        }
        let wrongType: [String: Any] = ["scale-resolutions": "not-an-array"]
        let wrongTypeData = try PropertyListSerialization.data(fromPropertyList: wrongType, format: .xml, options: 0)
        #expect(throws: (any Error).self) {
            try DisplayOverride.entryPixelSizes(inFile: wrongTypeData)
        }
    }
}
