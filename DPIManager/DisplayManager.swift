import Foundation
import CoreGraphics
import IOKit
import IOKit.graphics
import AppKit

/// Detects the connected displays.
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

        for displayID in activeDisplays {
            let vendorID = CGDisplayVendorNumber(displayID)
            let productID = CGDisplayModelNumber(displayID)

            let name = displayName(displayID: displayID) ?? "Display \(CGDisplayPixelsWide(displayID))x\(CGDisplayPixelsHigh(displayID))"

            let display = Display(
                id: displayID,
                vendorID: vendorID,
                productID: productID,
                name: name,
                nativeSize: nativeSize(displayID: displayID),
                isBuiltin: CGDisplayIsBuiltin(displayID) != 0,
                isMain: CGDisplayIsMain(displayID) != 0,
                currentMode: currentMode(displayID: displayID),
                physicalWidthMM: physicalWidthMM(displayID: displayID)
            )

            displays.append(display)
        }

        return displays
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

    /// The panel's native resolution: the larger of the EDID preferred timing and
    /// the mode macOS flags as native. Either can be too small: macOS sometimes
    /// guesses a smaller native size, and an EDID timing can't describe widths
    /// above 4095 (5K panels list a smaller timing there).
    private static func nativeSize(displayID: CGDirectDisplayID) -> PixelSize? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] ?? []
        let nativeModes = modes
            .filter { $0.ioFlags & UInt32(kDisplayModeNativeFlag) != 0 }
            .map { PixelSize(width: UInt32($0.pixelWidth), height: UInt32($0.pixelHeight)) }
        let candidates = nativeModes + [edidPreferredSize(displayID: displayID)].compactMap { $0 }
        return candidates.max { $0.area < $1.area }
    }

    private static func currentMode(displayID: CGDirectDisplayID) -> DisplayMode? {
        CGDisplayCopyDisplayMode(displayID).map {
            DisplayMode(pointSize: PixelSize(width: UInt32($0.width), height: UInt32($0.height)),
                        pixelSize: PixelSize(width: UInt32($0.pixelWidth), height: UInt32($0.pixelHeight)),
                        refreshRate: $0.refreshRate)
        }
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
}
