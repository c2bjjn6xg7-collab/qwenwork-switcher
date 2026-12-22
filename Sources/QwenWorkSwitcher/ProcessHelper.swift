import Foundation

struct ProcessOutput {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

struct RunningProcessInfo {
    let pid: pid_t
    let command: String
}

enum ProcessHelper {
    static func runProcess(executable: String, arguments: [String]) -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return ProcessOutput(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        return ProcessOutput(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }

    static func listRunningProcesses() -> [RunningProcessInfo] {
        let result = runProcess(executable: "/bin/ps", arguments: ["-axo", "pid=,command="])
        guard result.exitCode == 0 else {
            return []
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var list: [RunningProcessInfo] = []
        for rawLine in result.stdout.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2,
                  let pid = pid_t(parts[0]),
                  pid != selfPID else {
                continue
            }
            let command = String(parts[1])
            list.append(RunningProcessInfo(pid: pid, command: command))
        }
        return list
    }

    static func isAccessibilityOrAutomationError(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("assistive")
            || lower.contains("not authorized")
            || stderr.contains("-1719")
            || stderr.contains("-25211")
            || stderr.contains("-1743")
    }
}
