import Foundation

enum CLILocator {
    private static let lock = NSLock()
    private static var activeProcesses: [ObjectIdentifier: Process] = [:]

    static func resolveExecutable(named name: String) -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates: [String] = [
            "\(home)/.local/bin/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append("\(dir)/\(name)")
            }
        }
        var seen = Set<String>()
        for candidate in candidates {
            if seen.contains(candidate) { continue }
            seen.insert(candidate)
            if fm.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    /// Strips T3 ACP session override variables so `agy usage --json` reads
    /// the user's normal signed-in session even when launched from a T3 shell.
    static func cleanEnvironment(stripAntigravityOverrides: Bool) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if stripAntigravityOverrides {
            for key in Array(env.keys) {
                if key.hasPrefix("ANTIGRAVITY_") || key.hasPrefix("AGY_") || key == "GEMINI_HOME" {
                    env.removeValue(forKey: key)
                }
            }
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if env["HOME"] == nil || env["HOME"]?.isEmpty == true {
            env["HOME"] = home
        }
        let extraPaths = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var merged: [String] = []
        for entry in extraPaths + existing {
            if !entry.isEmpty && !merged.contains(entry) {
                merged.append(entry)
            }
        }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }

    static func register(_ process: Process) {
        lock.lock()
        activeProcesses[ObjectIdentifier(process)] = process
        lock.unlock()
    }

    static func unregister(_ process: Process) {
        lock.lock()
        activeProcesses.removeValue(forKey: ObjectIdentifier(process))
        lock.unlock()
    }

    static func activeProcessCount() -> Int {
        lock.lock()
        let count = activeProcesses.values.filter { $0.isRunning }.count
        lock.unlock()
        return count
    }

    static func terminateAllActive() {
        lock.lock()
        let procs = Array(activeProcesses.values)
        lock.unlock()
        for proc in procs where proc.isRunning {
            proc.terminate()
        }
    }

    static func forceKillIfRunning(_ process: Process, graceSeconds: TimeInterval = 0.4) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(graceSeconds)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }
}
