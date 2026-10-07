import Foundation

/// Runs a command off the main thread. stdout and stderr are kept apart (restic writes JSON to
/// stdout and warnings to stderr) and read concurrently so neither pipe can fill up and stall.
enum Shell {
    struct Result: Sendable {
        let status: Int32
        let output: String
        let errorOutput: String
    }

    static func run(_ executable: String, _ arguments: [String]) async -> Result {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(filePath: executable)
            process.arguments = arguments
            let stdout = Pipe(), stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            do { try process.run() } catch {
                return Result(status: -1, output: "", errorOutput: error.localizedDescription)
            }
            async let errorData = Task.detached { stderr.fileHandleForReading.readDataToEndOfFile() }.value
            let outputData = stdout.fileHandleForReading.readDataToEndOfFile()
            let errors = await errorData
            process.waitUntilExit()
            return Result(status: process.terminationStatus,
                          output: String(decoding: outputData, as: UTF8.self),
                          errorOutput: String(decoding: errors, as: UTF8.self))
        }.value
    }
}

/// State of one launchd job, read from `launchctl print`.
struct JobState: Equatable {
    var loaded = false
    var running = false
    var runs = 0
    var lastExit: Int?

    static func read(label: String) async -> JobState {
        let result = await Shell.run("/bin/launchctl", ["print", "gui/\(getuid())/\(label)"])
        guard result.status == 0 else { return JobState() }
        var state = JobState(loaded: true)
        for line in result.output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("state = ") { state.running = state.running || text == "state = running" }
            if text.hasPrefix("runs = ") { state.runs = Int(text.dropFirst(7)) ?? 0 }
            if text.hasPrefix("last exit code = ") { state.lastExit = Int(text.dropFirst(17)) }
        }
        return state
    }
}
