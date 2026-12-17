import Foundation

enum PrivilegedRunnerError: LocalizedError, Equatable {
    case canceled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .canceled: "Canceled."
        case .failed(let message): message
        }
    }
}

/// Runs an `InstallPlan` as root: in this process when it already is root (`sudo`),
/// otherwise by re-running the app's own binary as `DPIManager apply <plan.json>`
/// behind the standard macOS administrator prompt.
enum PrivilegedRunner {
    /// Returns the lines `PlanExecutor` logged.
    static func run(_ plan: InstallPlan) throws -> [String] {
        if geteuid() == 0 {
            return try PlanExecutor().execute(plan)
        }
        guard let executable = Bundle.main.executablePath else {
            throw PrivilegedRunnerError.failed("Can't find the DPIManager executable.")
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DPIManager-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workDir) }

        let planURL = workDir.appendingPathComponent("plan.json")
        try JSONEncoder().encode(plan).write(to: planURL)
        let output = try osascript(appleScript(executable: executable, planPath: planURL.path))
        return output.split(separator: "\n").map(String.init)
    }

    /// `do shell script` with both paths shell-quoted by AppleScript itself. Line endings are
    /// kept, or AppleScript would turn the output's `\n` into `\r`.
    static func appleScript(executable: String, planPath: String) -> String {
        "do shell script (quoted form of \(literal(executable))) & \" apply \" & (quoted form of \(literal(planPath)))"
            + " with administrator privileges without altering line endings"
    }

    /// Runs `script` and returns what it printed. Internal so tests can run a script without the prompt.
    static func osascript(_ script: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        // Read before waiting, so a full pipe can't stall the child.
        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errors = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw error(fromOSAScript: errors) }
        return output.trimmingCharacters(in: .newlines)
    }

    /// osascript reports `…: execution error: <message> (<number>)`; -128 means the prompt was canceled.
    static func error(fromOSAScript text: String) -> PrivilegedRunnerError {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("(-128)") { return .canceled }
        guard let match = text.firstMatch(of: /execution error: (?<message>.*) \(-?\d+\)$/.dotMatchesNewlines()) else {
            return .failed(text)
        }
        return .failed(String(match.message))
    }

    /// An AppleScript string literal.
    private static func literal(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
