import SwiftUI

// The command line tool runs only when the first argument is one of its commands.
// Anything else (Finder, Xcode, -psn_… and other launch arguments) starts the app.
let arguments = Array(CommandLine.arguments.dropFirst())
if let command = arguments.first, CommandLineTool.commands.contains(command) {
    var standardOutput = FileHandleStream(.standardOutput)
    exit(CommandLineTool.run(arguments, output: &standardOutput))
} else {
    DPIManagerApp.main()
}
