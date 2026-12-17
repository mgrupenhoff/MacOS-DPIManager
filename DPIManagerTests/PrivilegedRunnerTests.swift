import Foundation
import Testing
@testable import DPIManager

struct PrivilegedRunnerTests {
    @Test func appleScriptQuotesPaths() {
        let script = PrivilegedRunner.appleScript(executable: #"/Users/x/My Apps/D"P\M.app/Contents/MacOS/DPIManager"#,
                                                  planPath: "/tmp/a b/plan.json")
        #expect(script.contains(#"quoted form of "/Users/x/My Apps/D\"P\\M.app/Contents/MacOS/DPIManager""#))
        #expect(script.contains(#"quoted form of "/tmp/a b/plan.json""#))
        #expect(script.hasSuffix("with administrator privileges without altering line endings"))
    }

    /// Runs the generated script, minus the administrator prompt, against a fake executable
    /// in a folder whose name needs quoting: the arguments must arrive intact.
    @Test func pathsSurviveAppleScriptAndShellQuoting() throws {
        let root = try TempRoot()
        let folder = root.url.appendingPathComponent(#"My "Apps" \ here"#, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let executable = folder.appendingPathComponent("DPIManager")
        try Data("#!/bin/sh\nprintf '%s|%s\\n' \"$1\" \"$2\"\nprintf 'second line\\n'\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let planPath = folder.appendingPathComponent("plan 'x'.json").path

        let script = PrivilegedRunner.appleScript(executable: executable.path, planPath: planPath)
            .replacingOccurrences(of: " with administrator privileges", with: "")
        #expect(try PrivilegedRunner.osascript(script) == "apply|\(planPath)\nsecond line")
    }

    @Test func osascriptErrorsAreMapped() {
        #expect(PrivilegedRunner.error(fromOSAScript: "0:120: execution error: User canceled. (-128)\n") == .canceled)
        #expect(PrivilegedRunner.error(fromOSAScript: "0:150: execution error: error: disk full (1)\n") == .failed("error: disk full"))
        #expect(PrivilegedRunner.error(fromOSAScript: "something else") == .failed("something else"))
    }

    @Test func failingScriptThrowsItsMessage() {
        #expect(throws: PrivilegedRunnerError.failed("boom")) {
            try PrivilegedRunner.osascript(#"do shell script "echo boom >&2; exit 3""#)
        }
    }
}
