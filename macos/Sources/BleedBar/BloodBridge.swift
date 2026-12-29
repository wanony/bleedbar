import Foundation

enum ProviderId: String, Codable, CaseIterable, Equatable {
    case codex = "Codex"
    case ag = "Ag"

    var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .ag: return "Antigravity"
        }
    }

    var shortName: String {
        switch self {
        case .codex: return "Codex"
        case .ag: return "AG"
        }
    }
}

enum WindowKind: String, Codable, Equatable {
    case short5h = "Short5h"
    case weekly = "Weekly"
    case monthly = "Monthly"
    case custom = "Custom"
}

enum SnapshotStatus: String, Codable, Equatable {
    case fresh = "Fresh"
    case stale = "Stale"
    case exhausted = "Exhausted"
    case resetPending = "ResetPending"
    case offline = "Offline"
    case authRequired = "AuthRequired"
    case unavailable = "Unavailable"
}

enum DisplayMode: String, Codable, Equatable {
    case compact = "Compact"
    case bothWindows = "BothWindows"
    case custom = "Custom"
}

enum IconStyle: String, Codable, Equatable {
    case logo = "Logo"
    case chibi = "Chibi"
    case custom = "Custom"
}

enum ChibiPack: String, Codable, CaseIterable, Equatable {
    case standard = "Standard"
    case winter = "Winter"
    case pyjama = "Pyjama"

    var folderName: String {
        switch self {
        case .standard: return "mascots"
        case .winter: return "mascots-winter"
        case .pyjama: return "mascots-pyjama"
        }
    }

    var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .winter: return "Winter"
        case .pyjama: return "Pyjama"
        }
    }
}

struct QuotaWindow: Codable, Equatable {
    let kind: WindowKind
    let label: String
    let duration_mins: UInt32
    let remaining_bps: UInt32
    let reset_epoch: Int64?
}

struct ProviderSnapshot: Codable, Equatable {
    let provider: ProviderId
    let fetched_at: Int64
    let status: SnapshotStatus
    let windows: [QuotaWindow]
    let ordinary_usage_allowed: Bool?
    let limit_reached: Bool
    let reason: String

    static func unavailable(
        _ provider: ProviderId,
        fetchedAt: Int64,
        status: SnapshotStatus,
        reason: String
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            provider: provider,
            fetched_at: fetchedAt,
            status: status,
            windows: [],
            ordinary_usage_allowed: nil,
            limit_reached: false,
            reason: reason
        )
    }
}

struct ProviderConfig: Codable, Equatable {
    var provider: ProviderId
    var enabled: Bool
    var display_mode: DisplayMode
    var show_short_window: Bool
    var show_weekly_window: Bool
    var show_percent: Bool
    var show_countdown: Bool
    var icon_style: IconStyle

    static func defaultConfig(_ provider: ProviderId, enabled: Bool = true) -> ProviderConfig {
        ProviderConfig(
            provider: provider,
            enabled: enabled,
            display_mode: .compact,
            show_short_window: true,
            show_weekly_window: true,
            show_percent: true,
            show_countdown: true,
            icon_style: .logo
        )
    }
}

struct Preferences: Codable, Equatable {
    var version: UInt32
    var providers: [ProviderConfig]
    var chibi_pack: ChibiPack
    var refresh_interval_secs: UInt64
    var show_weekly_pace_chart: Bool

    static func defaults() -> Preferences {
        Preferences(
            version: 1,
            providers: [
                .defaultConfig(.codex, enabled: true),
                .defaultConfig(.ag, enabled: true),
            ],
            chibi_pack: .standard,
            refresh_interval_secs: 120,
            show_weekly_pace_chart: false
        )
    }
}

struct WeeklySample: Codable, Equatable {
    let ts: Int64
    let remaining_bps: UInt32
    let reset_epoch: Int64
}

struct ProviderHistory: Codable, Equatable {
    let provider: ProviderId
    let samples: [WeeklySample]

    static func empty(_ provider: ProviderId) -> ProviderHistory {
        ProviderHistory(provider: provider, samples: [])
    }
}

struct HistoryStoreData: Codable, Equatable {
    var version: UInt32 = 1
    var providers: [ProviderHistory]
}

enum ForecastKind: String, Codable, Equatable {
    case collecting = "Collecting"
    case noDecline = "NoDecline"
    case safeUntilReset = "SafeUntilReset"
    case projectedHit = "ProjectedHit"
    case exhausted = "Exhausted"
}

struct WeeklyPaceForecast: Codable, Equatable {
    let kind: ForecastKind
    let week_start_epoch: Int64
    let reset_epoch: Int64
    let current_remaining_bps: UInt32
    let burn_bps_per_hour: UInt32
    let projected_hit_epoch: Int64?
    let sample_count: UInt64
    let elapsed_secs: Int64
    let points: [WeeklySample]
}

struct EvaluatedWindow: Codable, Equatable {
    let label: String
    let remaining_percent: UInt32
    let remaining_bps: UInt32
    let reset_epoch: Int64?
    let countdown: String
    let reset_due: Bool
    let is_limiting: Bool
}

struct EvaluatedDisplay: Codable, Equatable {
    let provider: ProviderId
    let status: SnapshotStatus
    let menu_text: String
    let accessibility_value: String
    let is_stale: Bool
    let is_exhausted: Bool
    let needs_refresh: Bool
    let has_subminute_countdown: Bool
    let last_sync_age: String
    let reason: String
    let windows: [EvaluatedWindow]
}

private struct Envelope<T: Decodable>: Decodable {
    let ok: Bool
    let value: T?
    let error: String?
}

enum BloodBridgeError: Error, Equatable {
    case coreError(String)
    case trap(code: Int32, message: String)
    case bufferOverflow
    case decodeFailed
}

final class BloodBridge {
    static let shared = BloodBridge()
    static let defaultStaleAfterSecs: Int64 = 300

    private let lock = NSLock()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private init() {}

    func abiVersion() -> UInt32 {
        withBloodCall { bleedbar_abi_version() }
    }

    func normalizeAg(raw: Data, fetchedAt: Int64) -> Result<ProviderSnapshot, BloodBridgeError> {
        let envelopeResult: Result<Data, BloodBridgeError> = callGrowingBuffer { outPtr, outLen in
            raw.withUnsafeBytes { rawBuf in
                let base = rawBuf.bindMemory(to: UInt8.self).baseAddress
                return bleedbar_normalize_ag(base, rawBuf.count, fetchedAt, outPtr, outLen)
            }
        }
        return decodeEnvelope(envelopeResult)
    }

    func normalizeCodex(raw: Data, fetchedAt: Int64) -> Result<ProviderSnapshot, BloodBridgeError> {
        let envelopeResult: Result<Data, BloodBridgeError> = callGrowingBuffer { outPtr, outLen in
            raw.withUnsafeBytes { rawBuf in
                let base = rawBuf.bindMemory(to: UInt8.self).baseAddress
                return bleedbar_normalize_codex(base, rawBuf.count, fetchedAt, outPtr, outLen)
            }
        }
        return decodeEnvelope(envelopeResult)
    }

    func evaluateDisplay(
        snapshot: ProviderSnapshot,
        config: ProviderConfig,
        now: Int64,
        staleAfter: Int64 = BloodBridge.defaultStaleAfterSecs
    ) -> EvaluatedDisplay {
        guard
            let snapData = try? encoder.encode(snapshot),
            let cfgData = try? encoder.encode(config)
        else {
            return fallbackEvaluated(snapshot: snapshot)
        }
        let result: Result<Data, BloodBridgeError> = callGrowingBuffer { outPtr, outLen in
            snapData.withUnsafeBytes { sBuf in
                cfgData.withUnsafeBytes { cBuf in
                    let sBase = sBuf.bindMemory(to: UInt8.self).baseAddress
                    let cBase = cBuf.bindMemory(to: UInt8.self).baseAddress
                    return bleedbar_evaluate_display(
                        sBase, sBuf.count,
                        cBase, cBuf.count,
                        now, staleAfter,
                        outPtr, outLen
                    )
                }
            }
        }
        switch decodeEnvelope(result) as Result<EvaluatedDisplay, BloodBridgeError> {
        case .success(let evaluated):
            return evaluated
        case .failure:
            return fallbackEvaluated(snapshot: snapshot)
        }
    }

    func formatCountdown(now: Int64, resetEpoch: Int64) -> String {
        let result: Result<Data, BloodBridgeError> = callGrowingBuffer(initialCapacity: 64) { outPtr, outLen in
            bleedbar_format_countdown(now, resetEpoch, outPtr, outLen)
        }
        guard case .success(let data) = result, let str = String(data: data, encoding: .utf8) else {
            return "--"
        }
        return str
    }

    func nextRefreshDelay(
        snapshot: ProviderSnapshot?,
        now: Int64,
        consecutiveFailures: UInt32,
        baseIntervalSecs: UInt64
    ) -> UInt64 {
        let snapData = snapshot.flatMap { try? encoder.encode($0) } ?? Data()
        return withBloodCall {
            snapData.withUnsafeBytes { buf in
                let base = buf.bindMemory(to: UInt8.self).baseAddress
                return bleedbar_next_refresh_delay(base, buf.count, now, consecutiveFailures, baseIntervalSecs)
            }
        }
    }

    func normalizePreferences(raw: Data) -> Preferences {
        let result: Result<Data, BloodBridgeError> = callGrowingBuffer { outPtr, outLen in
            raw.withUnsafeBytes { rawBuf in
                let base = rawBuf.bindMemory(to: UInt8.self).baseAddress
                return bleedbar_normalize_prefs(base, rawBuf.count, outPtr, outLen)
            }
        }
        guard case .success(let data) = result, let prefs = try? decoder.decode(Preferences.self, from: data) else {
            return .defaults()
        }
        return prefs
    }

    func recordWeeklySample(history: ProviderHistory, snapshot: ProviderSnapshot) -> ProviderHistory {
        guard let hData = try? encoder.encode(history),
              let sData = try? encoder.encode(snapshot)
        else {
            return history
        }
        let result: Result<Data, BloodBridgeError> = callGrowingBuffer(initialCapacity: 32 * 1024) { outPtr, outLen in
            hData.withUnsafeBytes { hBuf in
                sData.withUnsafeBytes { sBuf in
                    bleedbar_record_weekly_sample(
                        hBuf.bindMemory(to: UInt8.self).baseAddress, hBuf.count,
                        sBuf.bindMemory(to: UInt8.self).baseAddress, sBuf.count,
                        outPtr, outLen
                    )
                }
            }
        }
        switch decodeEnvelope(result) as Result<ProviderHistory, BloodBridgeError> {
        case .success(let updated):
            return updated
        case .failure:
            return history
        }
    }

    func evaluateWeeklyPace(
        history: ProviderHistory,
        now: Int64,
        currentResetEpoch: Int64,
        currentRemainingBps: UInt32
    ) -> WeeklyPaceForecast? {
        guard let hData = try? encoder.encode(history) else { return nil }
        let result: Result<Data, BloodBridgeError> = callGrowingBuffer(initialCapacity: 32 * 1024) { outPtr, outLen in
            hData.withUnsafeBytes { hBuf in
                bleedbar_evaluate_weekly_pace(
                    hBuf.bindMemory(to: UInt8.self).baseAddress, hBuf.count,
                    now, currentResetEpoch, currentRemainingBps,
                    outPtr, outLen
                )
            }
        }
        switch decodeEnvelope(result) as Result<WeeklyPaceForecast, BloodBridgeError> {
        case .success(let forecast):
            return forecast
        case .failure:
            return nil
        }
    }

    private func decodeEnvelope<T: Decodable>(_ rawResult: Result<Data, BloodBridgeError>) -> Result<T, BloodBridgeError> {
        switch rawResult {
        case .failure(let err):
            return .failure(err)
        case .success(let data):
            guard let env = try? decoder.decode(Envelope<T>.self, from: data) else {
                return .failure(.decodeFailed)
            }
            if env.ok, let val = env.value {
                return .success(val)
            }
            return .failure(.coreError(env.error ?? "unknown_error"))
        }
    }

    private func withBloodCall<R>(_ body: () -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        let _ = bleedbar_rt_thread_enter()
        defer { bleedbar_rt_thread_leave() }
        return body()
    }

    private func callGrowingBuffer(
        initialCapacity: Int = 16 * 1024,
        _ invoke: (UnsafeMutablePointer<UInt8>, Int) -> Int64
    ) -> Result<Data, BloodBridgeError> {
        lock.lock()
        defer { lock.unlock() }
        let _ = bleedbar_rt_thread_enter()
        defer { bleedbar_rt_thread_leave() }

        var capacity = initialCapacity
        while capacity <= 256 * 1024 {
            var buffer = [UInt8](repeating: 0, count: capacity)
            let written = buffer.withUnsafeMutableBufferPointer { ptr -> Int64 in
                guard let base = ptr.baseAddress else { return -1 }
                return invoke(base, ptr.count)
            }
            let trapCode = bleedbar_rt_last_trap_code()
            if trapCode != 0 {
                let msgPtr = bleedbar_rt_last_trap_msg()
                let msg = msgPtr.map { String(cString: $0) } ?? "trap"
                return .failure(.trap(code: trapCode, message: msg))
            }
            if written == -2 {
                capacity *= 2
                continue
            }
            if written < 0 {
                return .failure(.coreError("abi_error"))
            }
            return .success(Data(buffer.prefix(Int(written))))
        }
        return .failure(.bufferOverflow)
    }

    private func fallbackEvaluated(snapshot: ProviderSnapshot) -> EvaluatedDisplay {
        EvaluatedDisplay(
            provider: snapshot.provider,
            status: .unavailable,
            menu_text: "--",
            accessibility_value: "\(snapshot.provider.displayName): unavailable",
            is_stale: true,
            is_exhausted: false,
            needs_refresh: true,
            has_subminute_countdown: false,
            last_sync_age: "never",
            reason: "bridge_error",
            windows: []
        )
    }
}
