import Foundation
import CoreGraphics
import IOKit
import IOKit.graphics
import AppKit

class DisplayManager: ObservableObject {
    @Published var displays: [Display] = []
    @Published var isLoading = false
    @Published var message = ""

    init() {
        fetchDisplays()
    }

    func fetchDisplays() {
        isLoading = true
        message = "Detecting displays..."

        Task { @MainActor in
            let newDisplays = DisplayManager.connectedDisplays()
            displays = newDisplays
            isLoading = false
            if newDisplays.isEmpty {
                message = "No displays found"
            } else {
                message = "Found \(newDisplays.count) display(s)"
            }
        }
    }

    /// The display to select first: the first external one, else the first.
    static func defaultDisplay(in displays: [Display]) -> Display? {
        displays.first { !$0.isBuiltin } ?? displays.first
    }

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
                isAppleSilicon: DisplayManager.isAppleSiliconMac,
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

    // ✅ New platform detection property
    static var isAppleSiliconMac: Bool {
        var sysinfo = utsname()
        uname(&sysinfo)
        let machineMirror = Mirror(reflecting: sysinfo.machine)
        let identifier = machineMirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }
        return identifier.contains("arm64")
    }

    
    func checkFontSmoothing(completion: @escaping (Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            task.arguments = ["-currentHost", "read", "-g", "AppleFontSmoothing"]

            let pipe = Pipe()
            task.standardOutput = pipe
            task.standardError = pipe

            do {
                try task.run()
                task.waitUntilExit()
            } catch {
                DispatchQueue.main.async { completion(-1) }
                return
            }

            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Not set"

            DispatchQueue.main.async {
                if let intValue = Int(output) {
                    completion(intValue)
                } else {
                    completion(-1)
                }
            }
        }
    }

    func applyFontSmoothing(value: Int, completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            task.arguments = ["-currentHost", "write", "-g", "AppleFontSmoothing", "-int", "\(value)"]

            do {
                try task.run()
                task.waitUntilExit()
            } catch {
                DispatchQueue.main.async {
                    completion(false, "Failed to launch defaults.")
                }
                return
            }

            DispatchQueue.main.async {
                if task.terminationStatus == 0 {
                    completion(true, "Font smoothing set to \(value). Please log out and log back in to apply changes.")
                } else {
                    completion(false, "Failed to set font smoothing.")
                }
            }
        }
    }



    func applySettings(display: Display, action: String, resolution: String, nativeSize: PixelSize?, icon: String, completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let enable = action == "enable"
                let log = try PrivilegedRunner.run(enable
                    ? Self.enablePlan(display: display, resolution: resolution, nativeSize: nativeSize)
                    : Self.disablePlan(display: display))
                let done = "HiDPI \(enable ? "enabled" : "disabled") for \(display.name). Please reboot to apply changes. You may uninstall this app."
                let backups = log.compactMap { $0.hasPrefix("backed up ") ? $0.components(separatedBy: " to ").last : nil }
                let message = backups.isEmpty ? done : done + "\n\nThe previous override was backed up to \(backups.joined(separator: ", "))."
                DispatchQueue.main.async { completion(true, message) }
            } catch {
                DispatchQueue.main.async { completion(false, error.localizedDescription) }
            }
        }
    }

    private static func enablePlan(display: Display, resolution: String, nativeSize: PixelSize?) throws -> InstallPlan {
        let override = DisplayOverride(
            vendorID: display.vendorID,
            productID: display.productID,
            sizes: try parseResolutions(resolution),
            nativeSize: nativeSize,
            targetDefaultPPMM: 10.0699301
        )
        return InstallPlan(actions: [.write(vendorID: display.vendorID, productID: display.productID, contents: try override.xmlData())],
                           enableDisplayResolution: WindowServerPreferences.displayResolutionEnabled() != true)
    }

    /// Removes only this display's override (backed up first); other displays from the
    /// same vendor share its directory.
    private static func disablePlan(display: Display) -> InstallPlan {
        InstallPlan(actions: [.remove(vendorID: display.vendorID, productID: display.productID)])
    }

    /// The native size typed into the UI, or nil when both fields are empty.
    static func parseNativeSize(width: String, height: String) throws -> PixelSize? {
        let width = width.trimmingCharacters(in: .whitespacesAndNewlines)
        let height = height.trimmingCharacters(in: .whitespacesAndNewlines)
        if width.isEmpty && height.isEmpty { return nil }
        guard let w = UInt32(width), let h = UInt32(height),
              (1...16384).contains(w), (1...16384).contains(h) else {
            throw NSError(domain: "HiDPI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid native resolution. Enter a width and height between 1 and 16384, or leave both empty."])
        }
        return PixelSize(width: w, height: h)
    }

    /// Workspace sizes for a preset name or a list of custom WIDTHxHEIGHT sizes.
    static func parseResolutions(_ resolution: String) throws -> [PixelSize] {
        var resolutionArray: [String] = []
        
        // Handle custom resolution input (can be multiple resolutions separated by spaces or commas)
        if resolution.contains("x") && !["1920x1080", "1920x1080 (fix underscaled)", "1920x1200", "2560x1440", "3000x2000", "3440x1440"].contains(resolution) {
            // Parse multiple custom resolutions
            let customResolutions = resolution
                .replacingOccurrences(of: ",", with: " ") // Replace commas with spaces
                .components(separatedBy: " ") // Split by spaces
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } // Trim whitespace
                .filter { !$0.isEmpty } // Remove empty strings
            
            for customRes in customResolutions {
                let parts = customRes.components(separatedBy: "x")
                // Cap at 16384 so width*2/height*2 can't overflow Int and crash.
                guard parts.count == 2,
                      let width = Int(parts[0]),
                      let height = Int(parts[1]),
                      (1...16384).contains(width),
                      (1...16384).contains(height) else {
                    throw NSError(domain: "HiDPI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid resolution '\(customRes)'. Use WIDTHxHEIGHT with each value between 1 and 16384 (e.g., 1856x1044)."])
                }
                resolutionArray.append(customRes)
            }
        } else {
            // Handle predefined resolutions
            switch resolution {
            case "1920x1080":
                resolutionArray = ["1680x945", "1440x810", "1280x720", "1024x576"]
            case "1920x1080 (fix underscaled)":
                resolutionArray = ["1680x945", "1424x802", "1280x720", "1024x576"]
            case "1920x1200":
                resolutionArray = ["1920x1200", "1680x1050", "1440x900", "1280x800", "1024x640"]
            case "2560x1440":
                resolutionArray = ["2560x1440", "2048x1152", "1920x1080", "1680x945", "1440x810", "1280x720"]
            case "3000x2000":
                resolutionArray = ["3000x2000", "2880x1920", "2250x1500", "1920x1280", "1680x1050", "1440x900", "1280x800"]
            case "3440x1440":
                resolutionArray = ["3440x1440", "2752x1152", "2580x1080", "2365x990", "1935x810", "1720x720"]
            default:
                throw NSError(domain: "HiDPI", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid resolution format"])
            }
        }
        
        return resolutionArray.compactMap { res in
            let components = res.split(separator: "x")
            guard components.count == 2,
                  let width = UInt32(components[0]),
                  let height = UInt32(components[1]) else {
                return nil
            }
            return PixelSize(width: width, height: height)
        }
    }
}
