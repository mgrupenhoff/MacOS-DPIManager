import Foundation

/// The Mac-wide `AppleFontSmoothing` setting, as the Settings window offers it.
enum FontSmoothing: CaseIterable {
    /// No value stored: macOS decides.
    case system, off, light, medium, strong

    init(value: Int?) {
        self = Self.allCases.first { $0.value == value } ?? .system
    }

    /// The stored number; nil for `system`, which deletes the key.
    var value: Int? {
        switch self {
        case .system: return nil
        case .off: return 0
        case .light: return 1
        case .medium: return 2
        case .strong: return 3
        }
    }

    var label: String {
        switch self {
        case .system: return "System"
        case .off: return "Off"
        case .light: return "Light"
        case .medium: return "Medium"
        case .strong: return "Strong"
        }
    }

    /// The stored number as is, nil when none is stored. It can be one no case has.
    static func storedValue() async -> Int? {
        let output = await defaults(["-currentHost", "read", "-g", "AppleFontSmoothing"])
        return output.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The `defaults` arguments that store the value, or delete the key for `system`.
    static func defaultsArguments(for smoothing: FontSmoothing) -> [String] {
        let key = ["-g", "AppleFontSmoothing"]
        return ["-currentHost"] + (smoothing.value.map { ["write"] + key + ["-int", "\($0)"] } ?? ["delete"] + key)
    }

    /// Stores the value, or deletes the key for `system`. Returns whether `defaults` succeeded.
    func apply() async -> Bool {
        await Self.defaults(Self.defaultsArguments(for: self)) != nil
    }

    /// Runs `defaults` off the main actor. Returns its output, nil when it fails.
    private static func defaults(_ arguments: [String]) async -> String? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()
            guard (try? process.run()) != nil else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
        }.value
    }
}
