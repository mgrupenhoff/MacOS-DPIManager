import Foundation
import CoreGraphics
import IOKit
import IOKit.graphics
import AppKit

enum DisplayModeError: LocalizedError, Equatable {
    case notAvailable
    case failed(Int32)

    var errorDescription: String? {
        switch self {
        case .notAvailable:
            "That size is no longer available on this display."
        case .failed(let code):
            "macOS couldn't switch the display mode (error \(code))."
        }
    }
}

/// Detects the connected displays and switches their modes through public CoreGraphics.
enum DisplayManager {
    /// On the main actor because `NSScreen` supplies the display names.
    @MainActor static func connectedDisplays() -> [Display] {
        var displayCount: UInt32 = 0
        var displays: [Display] = []
        var result = CGGetActiveDisplayList(0, nil, &displayCount)
        if result != .success {
            print("Error detecting displays: \(result.rawValue)")
            return []
        }

        var activeDisplays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        result = CGGetActiveDisplayList(displayCount, &activeDisplays, &displayCount)
        if result != .success {
            print("Error retrieving displays: \(result.rawValue)")
            return []
        }

        let backingLimits = framebufferBackingLimits()
        for displayID in activeDisplays {
            let vendorID = CGDisplayVendorNumber(displayID)
            let productID = CGDisplayModelNumber(displayID)

            let name = displayName(displayID: displayID) ?? "Display \(CGDisplayPixelsWide(displayID))x\(CGDisplayPixelsHigh(displayID))"
            let modes = allCGModes(displayID: displayID).map(displayMode(from:))

            let display = Display(
                id: displayID,
                vendorID: vendorID,
                productID: productID,
                name: name,
                nativeSize: nativeSize(displayID: displayID, modes: modes),
                isBuiltin: CGDisplayIsBuiltin(displayID) != 0,
                isMain: CGDisplayIsMain(displayID) != 0,
                currentMode: CGDisplayCopyDisplayMode(displayID).map(displayMode(from:)),
                physicalWidthMM: physicalWidthMM(displayID: displayID),
                modes: modes,
                isMirrored: CGDisplayIsInMirrorSet(displayID) != 0,
                maxBackingSize: backingLimits[DisplayModelID(vendorID: vendorID, productID: productID)]
            )

            displays.append(display)
        }

        return displays
    }

    /// Switches `displayID` permanently to the live CoreGraphics mode matching `mode`.
    @MainActor static func setMode(_ displayID: CGDirectDisplayID, to mode: DisplayMode) throws {
        let cgModes = allCGModes(displayID: displayID)
        guard let index = matchingModeIndex(for: mode, in: cgModes.map(displayMode(from:))) else {
            throw DisplayModeError.notAvailable
        }
        let match = cgModes[index]

        var config: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&config)
        guard begin == .success, let config else {
            throw DisplayModeError.failed(begin.rawValue)
        }

        let configure = CGConfigureDisplayWithDisplayMode(config, displayID, match, nil)
        guard configure == .success else {
            CGCancelDisplayConfiguration(config)
            throw DisplayModeError.failed(configure.rawValue)
        }

        let complete = CGCompleteDisplayConfiguration(config, .permanently)
        guard complete == .success else {
            throw DisplayModeError.failed(complete.rawValue)
        }
    }

    /// Picks the candidate matching `target`: exact `ioDisplayModeID` first, else a candidate with
    /// the same dimensions, whole-Hz rate and `isUsableForDesktop`, preferring the closest refresh rate.
    static func matchingModeIndex(for target: DisplayMode, in candidates: [DisplayMode]) -> Int? {
        if let id = target.ioDisplayModeID,
           let exact = candidates.firstIndex(where: { $0.ioDisplayModeID == id }) {
            return exact
        }
        return candidates.enumerated()
            .filter { $0.element.hasSameDimensionsAndRate(as: target) && $0.element.isUsableForDesktop == target.isUsableForDesktop }
            .min { abs($0.element.refreshRate - target.refreshRate) < abs($1.element.refreshRate - target.refreshRate) }?
            .offset
    }

    @MainActor private static func displayName(displayID: CGDirectDisplayID) -> String? {
        // Modern public API — works on Apple Silicon and Intel.
        // Returns the marketing/EDID name (e.g. "Samsung", "BenQ ").
        for screen in NSScreen.screens {
            if let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDirectDisplayID(screenNumber.uint32Value) == displayID {
                let name = screen.localizedName
                if !name.isEmpty {
                    return name
                }
            }
        }

        // Legacy IOKit fallback — works on Intel Macs running older macOS.
        var servicePortIterator = io_iterator_t()
        let matching = IOServiceMatching("IODisplayConnect")
        let kernResult = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &servicePortIterator)
        if kernResult != KERN_SUCCESS {
            return nil
        }

        var service = IOIteratorNext(servicePortIterator)
        while service != 0 {
            let infoDict = IODisplayCreateInfoDictionary(service, UInt32(kIODisplayOnlyPreferredName)).takeRetainedValue() as NSDictionary

            if let vendorID = infoDict[kDisplayVendorID] as? UInt32,
               let productID = infoDict[kDisplayProductID] as? UInt32 {
                if CGDisplayVendorNumber(displayID) == vendorID,
                   CGDisplayModelNumber(displayID) == productID {
                    if let productNameDict = infoDict["DisplayProductName"] as? NSDictionary,
                       let displayName = productNameDict.allValues.first as? String {
                        IOObjectRelease(service)
                        IOObjectRelease(servicePortIterator)
                        return displayName
                    }
                }
            }

            IOObjectRelease(service)
            service = IOIteratorNext(servicePortIterator)
        }
        IOObjectRelease(servicePortIterator)
        return nil
    }

    private static func allCGModes(displayID: CGDirectDisplayID) -> [CGDisplayMode] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        return CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] ?? []
    }

    private static func displayMode(from mode: CGDisplayMode) -> DisplayMode {
        DisplayMode(
            pointSize: PixelSize(width: UInt32(mode.width), height: UInt32(mode.height)),
            pixelSize: PixelSize(width: UInt32(mode.pixelWidth), height: UInt32(mode.pixelHeight)),
            refreshRate: mode.refreshRate,
            isNative: mode.ioFlags & UInt32(kDisplayModeNativeFlag) != 0,
            isDefault: mode.ioFlags & UInt32(kDisplayModeDefaultFlag) != 0,
            isUsableForDesktop: mode.isUsableForDesktopGUI(),
            ioDisplayModeID: mode.ioDisplayModeID
        )
    }

    /// The panel's native resolution: the larger of the EDID preferred timing and
    /// the mode macOS flags as native. Either can be too small: macOS sometimes
    /// guesses a smaller native size, and an EDID timing can't describe widths
    /// above 4095 (5K panels list a smaller timing there).
    private static func nativeSize(displayID: CGDirectDisplayID, modes: [DisplayMode]) -> PixelSize? {
        let nativeModes = modes.filter(\.isNative).map(\.pixelSize)
        let candidates = nativeModes + [edidPreferredSize(displayID: displayID)].compactMap { $0 }
        return candidates.max { $0.area < $1.area }
    }

    private static func physicalWidthMM(displayID: CGDirectDisplayID) -> Double? {
        let width = CGDisplayScreenSize(displayID).width
        return width > 0 ? width : nil
    }

    /// The preferred timing from the display's EDID in the IORegistry: "EDID" on
    /// Apple Silicon (IOPortTransportStateDisplayPort), "IODisplayEDID" on Intel.
    private static func edidPreferredSize(displayID: CGDirectDisplayID) -> PixelSize? {
        let vendor = CGDisplayVendorNumber(displayID)
        let product = CGDisplayModelNumber(displayID)
        let serial = CGDisplaySerialNumber(displayID)

        for key in ["EDID", "IODisplayEDID"] {
            var iterator = io_iterator_t()
            let matching = ["IOPropertyExistsMatch": key] as CFDictionary
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }

            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                guard let data = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? Data,
                      let edid = EDID(data),
                      edid.vendorID == vendor, edid.productID == product,
                      serial == 0 || edid.serialNumber == serial,
                      let size = edid.preferredSize else { continue }
                return size
            }
        }
        return nil
    }

    /// Each attached display model's framebuffer limit, from the framebuffers' `IOMFBMaxSrcPixels`
    /// (Apple Silicon). Two framebuffers showing one model give the smaller limit.
    private static func framebufferBackingLimits() -> [DisplayModelID: PixelSize] {
        var limits: [DisplayModelID: PixelSize] = [:]
        var iterator = io_iterator_t()
        let matching = ["IOPropertyExistsMatch": "IOMFBMaxSrcPixels"] as CFDictionary
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var properties: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dictionary = properties?.takeRetainedValue() as? [String: Any],
                  let (model, limit) = backingLimit(fromFramebuffer: dictionary) else { continue }
            limits[model] = limits[model].map {
                PixelSize(width: min($0.width, limit.width), height: min($0.height, limit.height))
            } ?? limit
        }
        return limits
    }

    /// The attached display's model and the largest source rectangle the framebuffer's pipes
    /// scale from: the widest and tallest non-zero `MaxSrcRect…ForPipe` values. Nil when either
    /// is missing, e.g. for a framebuffer with no display.
    static func backingLimit(fromFramebuffer properties: [String: Any]) -> (DisplayModelID, PixelSize)? {
        guard let product = (properties["DisplayAttributes"] as? [String: Any])?["ProductAttributes"] as? [String: Any],
              let vendorID = (product["LegacyManufacturerID"] as? NSNumber).flatMap({ UInt32(exactly: $0.uint64Value) }),
              let productID = (product["ProductID"] as? NSNumber).flatMap({ UInt32(exactly: $0.uint64Value) }),
              let maxSource = properties["IOMFBMaxSrcPixels"] as? [String: Any],
              let width = largestPipeValue(maxSource["MaxSrcRectWidthForPipe"]),
              let height = largestPipeValue(maxSource["MaxSrcRectHeightForPipe"]) else { return nil }
        return (DisplayModelID(vendorID: vendorID, productID: productID), PixelSize(width: width, height: height))
    }

    private static func largestPipeValue(_ value: Any?) -> UInt32? {
        (value as? [NSNumber])?.map(\.uint32Value).filter { $0 > 0 }.max()
    }
}
