import Foundation

enum RunnerDefaults {
    static let maxOutputBytes = 256 * 1024
    static let agTimeoutSecs: TimeInterval = 15.0
    static let codexTimeoutSecs: TimeInterval = 12.0
}

struct RunnerFailure: Error {
    let snapshot: ProviderSnapshot
}

struct RPCFailure: Error {
    let status: SnapshotStatus
    let reason: String
}

private func classifyTextFailure(_ text: String) -> (SnapshotStatus, String) {
    let lower = text.lowercased()
    if lower.contains("sign in") || lower.contains("login") || lower.contains("unauth") || lower.contains("not logged in") {
        return (.authRequired, "sign_in_required")
    }
    if lower.contains("network") || lower.contains("offline") || lower.contains("timed out") || lower.contains("could not resolve") || lower.contains("connection") {
        return (.offline, "network_error")
    }
    return (.unavailable, "cli_error")
}

private func readBounded(handle: FileHandle, limit: Int) -> Data {
    var result = Data()
    while result.count < limit {
        let chunk = handle.readData(ofLength: min(4096, limit - result.count))
        if chunk.isEmpty { break }
        result.append(chunk)
    }
    return result
}

enum AgRunner {
    static func fetchRaw(timeout: TimeInterval = RunnerDefaults.agTimeoutSecs) -> Result<(Data, Double), RunnerFailure> {
        let now = Int64(Date().timeIntervalSince1970)
        guard let executable = CLILocator.resolveExecutable(named: "agy") else {
            return .failure(RunnerFailure(snapshot: .unavailable(.ag, fetchedAt: now, status: .unavailable, reason: "cli_missing")))
        }

        let proc = Process()
        proc.executableURL = executable
        proc.arguments = ["usage", "--json"]
        proc.environment = CLILocator.cleanEnvironment(stripAntigravityOverrides: true)

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let start = CFAbsoluteTimeGetCurrent()
        do {
            try proc.run()
        } catch {
            return .failure(RunnerFailure(snapshot: .unavailable(.ag, fetchedAt: now, status: .unavailable, reason: "spawn_failed")))
        }

        CLILocator.register(proc)
        defer { CLILocator.unregister(proc) }

        var timedOut = false
        let stateLock = NSLock()
        let workItem = DispatchWorkItem {
            if proc.isRunning {
                stateLock.lock()
                timedOut = true
                stateLock.unlock()
                CLILocator.forceKillIfRunning(proc)
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: workItem)

        var stdoutData = Data()
        var stderrData = Data()
        let readGroup = DispatchGroup()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutData = readBounded(handle: stdoutPipe.fileHandleForReading, limit: RunnerDefaults.maxOutputBytes)
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData = readBounded(handle: stderrPipe.fileHandleForReading, limit: 16 * 1024)
            readGroup.leave()
        }

        proc.waitUntilExit()
        workItem.cancel()
        readGroup.wait()

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        stateLock.lock()
        let didTimeout = timedOut
        stateLock.unlock()

        if didTimeout {
            return .failure(RunnerFailure(snapshot: .unavailable(.ag, fetchedAt: now, status: .offline, reason: "timeout")))
        }

        if proc.terminationStatus != 0 {
            let combined = (String(data: stderrData, encoding: .utf8) ?? "") + "\n" + (String(data: stdoutData, encoding: .utf8) ?? "")
            let (status, reason) = classifyTextFailure(combined)
            return .failure(RunnerFailure(snapshot: .unavailable(.ag, fetchedAt: now, status: status, reason: reason)))
        }

        // Handle sign-in prompt returned on stdout even with exit 0.
        if let text = String(data: stdoutData, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
            let (status, reason) = classifyTextFailure(text)
            return .failure(RunnerFailure(snapshot: .unavailable(.ag, fetchedAt: now, status: status, reason: reason)))
        }

        return .success((stdoutData, elapsedMs))
    }

    static func fetch(now: Int64 = Int64(Date().timeIntervalSince1970)) -> (snapshot: ProviderSnapshot, latencyMs: Double) {
        switch fetchRaw() {
        case .failure(let err):
            return (err.snapshot, 0)
        case .success(let (data, ms)):
            let fetchTs = Int64(Date().timeIntervalSince1970)
            switch BloodBridge.shared.normalizeAg(raw: data, fetchedAt: fetchTs) {
            case .success(let snap):
                return (snap, ms)
            case .failure(let err):
                let reason: String
                switch err {
                case .coreError(let code): reason = code
                case .trap: reason = "core_trap"
                case .bufferOverflow: reason = "oversized"
                case .decodeFailed: reason = "decode_failed"
                }
                return (.unavailable(.ag, fetchedAt: now, status: .unavailable, reason: reason), ms)
            }
        }
    }
}

enum CodexRunner {
    private static func sendLine(_ object: [String: Any], to handle: FileHandle) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        data.append(0x0A)
        do {
            try handle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    private static func readJSONResponse(
        from handle: FileHandle,
        matchingId targetId: Int,
        deadline: CFAbsoluteTime,
        buffer: inout Data
    ) -> Result<Data, RPCFailure> {
        while CFAbsoluteTimeGetCurrent() < deadline {
            if let newlineIdx = buffer.firstIndex(of: 0x0A) {
                let lineData = Data(buffer[buffer.startIndex..<newlineIdx])
                buffer.removeSubrange(buffer.startIndex...newlineIdx)
                guard !lineData.isEmpty else { continue }
                guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                    continue
                }
                if let idNum = obj["id"] as? Int, idNum == targetId {
                    return .success(lineData)
                }
                continue
            }
            if buffer.count > RunnerDefaults.maxOutputBytes {
                return .failure(RPCFailure(status: .unavailable, reason: "oversized"))
            }
            let chunk = handle.availableData
            if chunk.isEmpty {
                return .failure(RPCFailure(status: .unavailable, reason: "eof"))
            }
            buffer.append(chunk)
        }
        return .failure(RPCFailure(status: .offline, reason: "timeout"))
    }

    static func fetchRaw(timeout: TimeInterval = RunnerDefaults.codexTimeoutSecs) -> Result<(Data, Double), RunnerFailure> {
        let now = Int64(Date().timeIntervalSince1970)
        guard let executable = CLILocator.resolveExecutable(named: "codex") else {
            return .failure(RunnerFailure(snapshot: .unavailable(.codex, fetchedAt: now, status: .unavailable, reason: "cli_missing")))
        }

        let proc = Process()
        proc.executableURL = executable
        proc.arguments = ["app-server", "--listen", "stdio://"]
        proc.environment = CLILocator.cleanEnvironment(stripAntigravityOverrides: false)

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let start = CFAbsoluteTimeGetCurrent()
        let deadline = start + timeout
        do {
            try proc.run()
        } catch {
            return .failure(RunnerFailure(snapshot: .unavailable(.codex, fetchedAt: now, status: .unavailable, reason: "spawn_failed")))
        }

        CLILocator.register(proc)

        var stderrData = Data()
        let stderrGroup = DispatchGroup()
        stderrGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData = readBounded(handle: stderrPipe.fileHandleForReading, limit: 16 * 1024)
            stderrGroup.leave()
        }

        let workItem = DispatchWorkItem {
            if proc.isRunning {
                CLILocator.forceKillIfRunning(proc)
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: workItem)

        defer {
            workItem.cancel()
            try? stdinPipe.fileHandleForWriting.close()
            CLILocator.forceKillIfRunning(proc)
            proc.waitUntilExit()
            stderrGroup.wait()
            CLILocator.unregister(proc)
        }

        let initMsg: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": [
                "clientInfo": ["name": "bleedbar", "version": "0.1.0"],
                "capabilities": [:] as [String: Any],
            ],
        ]
        guard sendLine(initMsg, to: stdinPipe.fileHandleForWriting) else {
            return .failure(RunnerFailure(snapshot: .unavailable(.codex, fetchedAt: now, status: .unavailable, reason: "write_failed")))
        }

        var readBuf = Data()
        switch readJSONResponse(from: stdoutPipe.fileHandleForReading, matchingId: 1, deadline: deadline, buffer: &readBuf) {
        case .failure(let rpcErr):
            let errText = String(data: stderrData, encoding: .utf8) ?? ""
            if rpcErr.reason == "eof" && !errText.isEmpty {
                let (cStatus, cReason) = classifyTextFailure(errText)
                return .failure(RunnerFailure(snapshot: .unavailable(.codex, fetchedAt: now, status: cStatus, reason: cReason)))
            }
            return .failure(RunnerFailure(snapshot: .unavailable(.codex, fetchedAt: now, status: rpcErr.status, reason: rpcErr.reason)))
        case .success(let initResp):
            if let obj = try? JSONSerialization.jsonObject(with: initResp) as? [String: Any], obj["error"] != nil {
                return .failure(RunnerFailure(snapshot: .unavailable(.codex, fetchedAt: now, status: .unavailable, reason: "init_failed")))
            }
        }

        let initializedMsg: [String: Any] = ["jsonrpc": "2.0", "method": "initialized", "params": [:] as [String: Any]]
        let readMsg: [String: Any] = ["jsonrpc": "2.0", "id": 2, "method": "account/rateLimits/read", "params": [:] as [String: Any]]
        guard sendLine(initializedMsg, to: stdinPipe.fileHandleForWriting),
              sendLine(readMsg, to: stdinPipe.fileHandleForWriting)
        else {
            return .failure(RunnerFailure(snapshot: .unavailable(.codex, fetchedAt: now, status: .unavailable, reason: "write_failed")))
        }

        switch readJSONResponse(from: stdoutPipe.fileHandleForReading, matchingId: 2, deadline: deadline, buffer: &readBuf) {
        case .failure(let rpcErr):
            return .failure(RunnerFailure(snapshot: .unavailable(.codex, fetchedAt: now, status: rpcErr.status, reason: rpcErr.reason)))
        case .success(let respData):
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            if let obj = try? JSONSerialization.jsonObject(with: respData) as? [String: Any],
               let errObj = obj["error"] as? [String: Any] {
                let msg = (errObj["message"] as? String) ?? ""
                let (st, reason) = classifyTextFailure(msg)
                return .failure(RunnerFailure(snapshot: .unavailable(.codex, fetchedAt: now, status: st, reason: reason)))
            }
            return .success((respData, elapsedMs))
        }
    }

    static func fetch(now: Int64 = Int64(Date().timeIntervalSince1970)) -> (snapshot: ProviderSnapshot, latencyMs: Double) {
        switch fetchRaw() {
        case .failure(let err):
            return (err.snapshot, 0)
        case .success(let (data, ms)):
            let fetchTs = Int64(Date().timeIntervalSince1970)
            switch BloodBridge.shared.normalizeCodex(raw: data, fetchedAt: fetchTs) {
            case .success(let snap):
                return (snap, ms)
            case .failure(let err):
                let reason: String
                switch err {
                case .coreError(let code): reason = code
                case .trap: reason = "core_trap"
                case .bufferOverflow: reason = "oversized"
                case .decodeFailed: reason = "decode_failed"
                }
                return (.unavailable(.codex, fetchedAt: now, status: .unavailable, reason: reason), ms)
            }
        }
    }
}
