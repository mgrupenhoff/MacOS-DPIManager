import Foundation
import IOKit

/// One `IOMobileFramebufferAP` service in the IORegistry and its current dithering state.
struct Framebuffer: Equatable, Sendable {
    let registryID: UInt64
    let isExternal: Bool
    /// Value of the `enableDither` property, or nil when the service does not expose it.
    let ditherEnabled: Bool?

    /// `built-in` or `external`, as the `dithering` command and the watcher log name it.
    var kind: String { isExternal ? "external" : "built-in" }
}

/// Reads and writes temporal dithering (`enableDither`) on Apple Silicon framebuffers through IOKit.
enum Dithering {
    /// Everything `Dithering` reads from or writes to IOKit. Tests replace it with fakes.
    struct Environment {
        var framebuffers: () -> [Framebuffer]
        var setDither: (UInt64, Bool) -> kern_return_t

        static let live = Environment(
            framebuffers: Dithering.readFramebuffers,
            setDither: Dithering.setDither
        )
    }

    /// The outcome of attempting to change `enableDither` on one framebuffer.
    struct Change: Equatable, Sendable {
        let framebuffer: Framebuffer
        let result: kern_return_t
    }

    /// Sets `enableDither` to `enabled` on every framebuffer whose current value differs.
    /// Framebuffers without the property or already matching `enabled` are skipped.
    static func apply(enabled: Bool, environment: Environment = .live) -> [Change] {
        environment.framebuffers().compactMap { framebuffer in
            guard let current = framebuffer.ditherEnabled, current != enabled else { return nil }
            let result = environment.setDither(framebuffer.registryID, enabled)
            return Change(framebuffer: framebuffer, result: result)
        }
    }

    /// Whether at least one framebuffer exposes `enableDither`.
    static func isSupported(environment: Environment = .live) -> Bool {
        environment.framebuffers().contains { $0.ditherEnabled != nil }
    }

    /// A line describing the displays when they don't match `setting`, nil when they do.
    static func mismatch(_ framebuffers: [Framebuffer], setting: DitheringSetting) -> String? {
        let states = framebuffers.compactMap(\.ditherEnabled)
        guard !states.isEmpty else { return "Not available on this Mac." }

        let expected = setting == .system
        let count = states.count { $0 != expected }
        guard count > 0 else { return nil }
        let displays = count < states.count ? "\(count) of \(states.count) displays"
            : count == 1 ? "1 display" : "\(count) displays"
        switch setting {
        case .off: return "Dithering is still on for \(displays)."
        case .system: return "Dithering is off on \(displays) until the next restart."
        }
    }

    private static func readFramebuffers() -> [Framebuffer] {
        var iterator = io_iterator_t()
        guard let matching = IOServiceMatching("IOMobileFramebufferAP"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var result: [Framebuffer] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var registryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &registryID) == KERN_SUCCESS else { continue }
            result.append(Framebuffer(
                registryID: registryID,
                isExternal: boolProperty("external", on: service) ?? false,
                ditherEnabled: boolProperty("enableDither", on: service)
            ))
        }
        return result
    }

    private static func setDither(registryID: UInt64, enabled: Bool) -> kern_return_t {
        guard let matching = IORegistryEntryIDMatching(registryID) else { return KERN_FAILURE }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return KERN_FAILURE }
        defer { IOObjectRelease(service) }
        return IORegistryEntrySetCFProperty(
            service,
            "enableDither" as CFString,
            enabled ? kCFBooleanTrue : kCFBooleanFalse
        )
    }

    private static func boolProperty(_ key: String, on service: io_registry_entry_t) -> Bool? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)
            .flatMap { boolValue($0.takeRetainedValue()) }
    }

    /// Decodes an IORegistry property value as a Bool. Drivers store flags as booleans, numbers or
    /// raw data (any non-zero byte means true). Returns nil for empty data and unrecognized types.
    static func boolValue(_ value: Any) -> Bool? {
        switch value {
        case let data as Data:
            data.isEmpty ? nil : data.contains { $0 != 0 }
        case let number as NSNumber:
            number.boolValue
        default:
            nil
        }
    }
}
