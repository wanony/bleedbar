import AppKit
import Foundation

private func runRedactedProbe() -> Int32 {
    let now = Int64(Date().timeIntervalSince1970)
    let codexRes = CodexRunner.fetch(now: now)
    let agRes = AgRunner.fetch(now: now)

    func summarize(_ label: String, _ res: (snapshot: ProviderSnapshot, latencyMs: Double)) -> [String: Any] {
        let snap = res.snapshot
        let windows = snap.windows.map { w -> [String: Any] in
            let validRange = w.remaining_bps <= 10000
            let hasReset = w.reset_epoch != nil
            let cd = w.reset_epoch.map { BloodBridge.shared.formatCountdown(now: now, resetEpoch: $0) } ?? "none"
            let resetIsFuture = w.reset_epoch.map { $0 > now } ?? false
            return [
                "label": w.label,
                "remaining_in_range": validRange,
                "has_reset": hasReset,
                "reset_in_future": resetIsFuture,
                "countdown": cd,
            ]
        }
        return [
            "provider": label,
            "status": snap.status.rawValue,
            "reason": snap.reason,
            "window_count": snap.windows.count,
            "latency_ms": Int(res.latencyMs.rounded()),
            "windows": windows,
        ]
    }

    let report: [String: Any] = [
        "abi_version": BloodBridge.shared.abiVersion(),
        "providers": [
            summarize("codex", codexRes),
            summarize("ag", agRes),
        ],
    ]
    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
       let str = String(data: data, encoding: .utf8) {
        print(str)
    }

    let okStatuses: Set<SnapshotStatus> = [.fresh, .exhausted]
    let bothOK = okStatuses.contains(codexRes.snapshot.status) && okStatuses.contains(agRes.snapshot.status)
    return bothOK ? 0 : 1
}

private func codexWindowMatches(
    window: QuotaWindow,
    durationMins: UInt32?,
    expectedBps: UInt32,
    expectedReset: Int64?
) -> Bool {
    let durationOk: Bool = (durationMins == nil) || (window.duration_mins == durationMins)
    return durationOk && window.remaining_bps == expectedBps && window.reset_epoch == expectedReset
}

private func agWindowMatches(
    window: QuotaWindow,
    label: String,
    expectedBps: UInt32,
    expectedReset: Int64?
) -> Bool {
    window.label == label && window.remaining_bps == expectedBps && window.reset_epoch == expectedReset
}

private func runLiveCompare() -> Int32 {
    let now = Int64(Date().timeIntervalSince1970)
    var mismatches = 0

    // Compare Codex live raw JSON against Blood-normalized snapshot.
    switch CodexRunner.fetchRaw() {
    case .failure(let err):
        let failSnap = err.snapshot
        print("codex: UNAVAILABLE (\(failSnap.status.rawValue):\(failSnap.reason))")
        mismatches += 1
    case .success(let (raw, ms)):
        guard case .success(let norm) = BloodBridge.shared.normalizeCodex(raw: raw, fetchedAt: now),
              let root = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let rl = result["rateLimits"] as? [String: Any]
        else {
            print("codex: PARSE_MISMATCH")
            mismatches += 1
            break
        }
        var checked = 0
        for slotKey in ["primary", "secondary"] {
            if let winObj = rl[slotKey] as? [String: Any],
               let used = (winObj["usedPercent"] as? NSNumber)?.doubleValue {
                let expectedBps = UInt32(max(0, min(10000, ((100.0 - used) * 100.0).rounded())))
                let expectedReset = (winObj["resetsAt"] as? NSNumber)?.int64Value
                let dur = (winObj["windowDurationMins"] as? NSNumber)?.uint32Value
                let found = norm.windows.contains { w in
                    codexWindowMatches(window: w, durationMins: dur, expectedBps: expectedBps, expectedReset: expectedReset)
                }
                if found {
                    checked += 1
                } else {
                    mismatches += 1
                }
            }
        }
        print("codex: \(mismatches == 0 && checked > 0 ? "MATCH" : "MISMATCH") windows_checked=\(checked) latency_ms=\(Int(ms.rounded()))")
    }

    // Compare AG live raw JSON (gemini-* only, ignoring 3p-*) against Blood-normalized snapshot.
    switch AgRunner.fetchRaw() {
    case .failure(let err):
        let failSnap = err.snapshot
        print("ag: UNAVAILABLE (\(failSnap.status.rawValue):\(failSnap.reason))")
        mismatches += 1
    case .success(let (raw, ms)):
        guard case .success(let norm) = BloodBridge.shared.normalizeAg(raw: raw, fetchedAt: now),
              let root = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let cmd = root["command"] as? [String: Any],
              let data = cmd["data"] as? [String: Any],
              let groups = data["groups"] as? [[String: Any]]
        else {
            print("ag: PARSE_MISMATCH")
            mismatches += 1
            break
        }
        var checked = 0
        var agMismatches = 0
        let iso = ISO8601DateFormatter()
        for g in groups {
            guard let buckets = g["buckets"] as? [[String: Any]] else { continue }
            for b in buckets {
                guard let id = b["id"] as? String, id.hasPrefix("gemini-") else { continue }
                guard let win = b["window"] as? String,
                      let frac = (b["remaining_fraction"] as? NSNumber)?.doubleValue
                else {
                    agMismatches += 1
                    continue
                }
                let expectedBps = UInt32(max(0, min(10000, (frac * 10000.0).rounded())))
                let expectedReset: Int64? = (b["reset_time"] as? String).flatMap { iso.date(from: $0) }.map { Int64($0.timeIntervalSince1970) }
                let found = norm.windows.contains { w in
                    agWindowMatches(window: w, label: win, expectedBps: expectedBps, expectedReset: expectedReset)
                }
                if found {
                    checked += 1
                } else {
                    agMismatches += 1
                }
            }
        }
        let no3pLeaked = !norm.windows.contains(where: { $0.label.contains("3p") })
        if !no3pLeaked { agMismatches += 1 }
        mismatches += agMismatches
        print("ag: \(agMismatches == 0 && checked > 0 ? "MATCH" : "MISMATCH") windows_checked=\(checked) no_3p=\(no3pLeaked) latency_ms=\(Int(ms.rounded()))")
    }

    return mismatches == 0 ? 0 : 1
}

private let launchStart = CFAbsoluteTimeGetCurrent()
private let args = CommandLine.arguments

if let idx = args.firstIndex(of: "--render-preview"), idx + 1 < args.count {
    let outURL = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
    let useFallback = args.contains("--fallback-logos")
    exit(PreviewRenderer.render(to: outURL, fallbackLogos: useFallback))
}
if args.contains("--test-integration") {
    exit(IntegrationTests.runAll())
}
if args.contains("--probe-redacted") {
    exit(runRedactedProbe())
}
if args.contains("--verify-live-compare") {
    exit(runLiveCompare())
}

var benchLogPath: String? = nil
if let idx = args.firstIndex(of: "--benchmark-log"), idx + 1 < args.count {
    benchLogPath = args[idx + 1]
}
let exitAfterFirst = args.contains("--benchmark-exit")

let app = NSApplication.shared
let delegate = AppDelegate(
    startupStartTime: launchStart,
    benchmarkLogPath: benchLogPath,
    exitAfterFirstRender: exitAfterFirst
)
app.delegate = delegate
app.run()
