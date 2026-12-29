import AppKit
import Foundation

struct UIStateSnapshot: Equatable {
    let preferences: Preferences
    let evaluated: [ProviderId: EvaluatedDisplay]
    let inFlight: Set<ProviderId>
    let forecasts: [ProviderId: WeeklyPaceForecast]
    let customAvatarRevision: UInt64
    let nowEpoch: Int64

    func enabledProviders() -> [ProviderConfig] {
        preferences.providers.filter { $0.enabled }
    }

    func config(for provider: ProviderId) -> ProviderConfig {
        preferences.providers.first(where: { $0.provider == provider }) ?? .defaultConfig(provider)
    }
}

final class QuotaController {
    let store: PreferencesStore
    let historyStore: WeeklyHistoryStore
    private(set) var preferences: Preferences
    private(set) var snapshots: [ProviderId: ProviderSnapshot] = [:]
    private(set) var evaluated: [ProviderId: EvaluatedDisplay] = [:]
    private(set) var inFlight: Set<ProviderId> = []
    private(set) var lastLatencyMs: [ProviderId: Double] = [:]
    private(set) var uiState: UIStateSnapshot

    var currentTickInterval: TimeInterval { tickTimer?.timeInterval ?? 0 }
    var onUpdate: ((UIStateSnapshot) -> Void)?

    private var consecutiveFailures: [ProviderId: UInt32] = [:]
    private var nextFetchAt: [ProviderId: Int64] = [:]
    private var tickTimer: Timer?
    private var popoverVisible = false
    private var popoverShowingSettings = false
    private var isSleeping = false
    private var observers: [NSObjectProtocol] = []
    private var firstLiveRenderCallback: (() -> Void)?

    private let workerQueue = DispatchQueue(label: "com.wanony.bleedbar.fetcher", qos: .utility, attributes: .concurrent)

    init(
        store: PreferencesStore = PreferencesStore(),
        historyStore: WeeklyHistoryStore = WeeklyHistoryStore(),
        onFirstLiveRender: (() -> Void)? = nil
    ) {
        self.store = store
        self.historyStore = historyStore
        let loaded = store.load()
        self.preferences = loaded
        self.firstLiveRenderCallback = onFirstLiveRender
        self.uiState = UIStateSnapshot(
            preferences: loaded,
            evaluated: [:],
            inFlight: [],
            forecasts: [:],
            customAvatarRevision: IconAssets.shared.customAvatarRevision,
            nowEpoch: 0
        )
        recomputeAll(now: currentEpoch())
    }

    func weeklyForecast(for provider: ProviderId, now: Int64? = nil) -> WeeklyPaceForecast? {
        guard let snap = snapshots[provider],
              let weekly = snap.windows.first(where: { $0.kind == .weekly }),
              let reset = weekly.reset_epoch
        else {
            return nil
        }
        return BloodBridge.shared.evaluateWeeklyPace(
            history: historyStore.history(for: provider),
            now: now ?? currentEpoch(),
            currentResetEpoch: reset,
            currentRemainingBps: weekly.remaining_bps
        )
    }

    deinit {
        stop()
    }

    func start() {
        registerWorkspaceObservers()
        scheduleTickTimer(subsecondOrFast: false)
        refreshAll(force: true)
    }

    func stop() {
        tickTimer?.invalidate()
        tickTimer = nil
        for token in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        observers.removeAll()
        CLILocator.terminateAllActive()
    }

    func setPopoverVisible(_ visible: Bool) {
        setPopoverMode(visible: visible, showingSettings: visible ? popoverShowingSettings : false)
    }

    func setPopoverMode(visible: Bool, showingSettings: Bool) {
        popoverVisible = visible
        popoverShowingSettings = visible ? showingSettings : false
        if visible {
            recomputeAll(now: currentEpoch())
            onUpdate?(uiState)
        }
        updateTickCadence()
    }

    func enabledProviders() -> [ProviderConfig] {
        preferences.providers.filter { $0.enabled }
    }

    func config(for provider: ProviderId) -> ProviderConfig {
        preferences.providers.first(where: { $0.provider == provider }) ?? .defaultConfig(provider)
    }

    func updatePreferences(_ updated: Preferences) {
        let saved = store.save(updated)
        preferences = saved
        let now = currentEpoch()
        recomputeAll(now: now)
        onUpdate?(uiState)
        // Trigger immediate fetch if a provider was re-enabled with no snapshot yet.
        for cfg in saved.providers where cfg.enabled && snapshots[cfg.provider] == nil {
            fetchProvider(cfg.provider, force: true)
        }
        updateTickCadence()
    }

    func setProviderEnabled(_ provider: ProviderId, enabled: Bool) {
        var next = preferences
        if let idx = next.providers.firstIndex(where: { $0.provider == provider }) {
            next.providers[idx].enabled = enabled
        }
        updatePreferences(next)
    }

    func moveProvider(_ provider: ProviderId, delta: Int) {
        var next = preferences
        guard let idx = next.providers.firstIndex(where: { $0.provider == provider }) else { return }
        let target = idx + delta
        guard target >= 0 && target < next.providers.count else { return }
        next.providers.swapAt(idx, target)
        updatePreferences(next)
    }

    func updateProviderConfig(_ provider: ProviderId, _ mutate: (inout ProviderConfig) -> Void) {
        var next = preferences
        guard let idx = next.providers.firstIndex(where: { $0.provider == provider }) else { return }
        mutate(&next.providers[idx])
        updatePreferences(next)
    }

    func refreshAll(force: Bool = true) {
        guard !isSleeping else { return }
        for cfg in preferences.providers where cfg.enabled {
            fetchProvider(cfg.provider, force: force)
        }
    }

    func refreshProvider(_ provider: ProviderId) {
        guard !isSleeping else { return }
        fetchProvider(provider, force: true)
    }

    private func fetchProvider(_ provider: ProviderId, force: Bool) {
        guard !inFlight.contains(provider) else { return }
        let now = currentEpoch()
        if !force, let due = nextFetchAt[provider], now < due {
            return
        }
        inFlight.insert(provider)
        recomputeAll(now: now)
        onUpdate?(uiState)

        workerQueue.async { [weak self] in
            let result: (snapshot: ProviderSnapshot, latencyMs: Double)
            switch provider {
            case .codex:
                result = CodexRunner.fetch(now: now)
            case .ag:
                result = AgRunner.fetch(now: now)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.inFlight.remove(provider)
                self.lastLatencyMs[provider] = result.latencyMs
                let doneNow = self.currentEpoch()

                if result.snapshot.status == .fresh || result.snapshot.status == .exhausted || result.snapshot.status == .resetPending {
                    self.snapshots[provider] = result.snapshot
                    self.consecutiveFailures[provider] = 0
                    self.historyStore.record(snapshot: result.snapshot)
                } else {
                    let prevFails = self.consecutiveFailures[provider] ?? 0
                    self.consecutiveFailures[provider] = prevFails + 1
                    // Keep last good windows visible with stale flag if offline, or show explicit error if none yet.
                    if let prev = self.snapshots[provider], !prev.windows.isEmpty, result.snapshot.status == .offline {
                        self.snapshots[provider] = ProviderSnapshot(
                            provider: prev.provider,
                            fetched_at: prev.fetched_at,
                            status: .stale,
                            windows: prev.windows,
                            ordinary_usage_allowed: prev.ordinary_usage_allowed,
                            limit_reached: prev.limit_reached,
                            reason: result.snapshot.reason
                        )
                    } else {
                        self.snapshots[provider] = result.snapshot
                    }
                }

                let delay = BloodBridge.shared.nextRefreshDelay(
                    snapshot: self.snapshots[provider],
                    now: doneNow,
                    consecutiveFailures: self.consecutiveFailures[provider] ?? 0,
                    baseIntervalSecs: self.preferences.refresh_interval_secs
                )
                self.nextFetchAt[provider] = doneNow + Int64(delay)
                self.recomputeAll(now: doneNow)
                self.onUpdate?(self.uiState)
                self.updateTickCadence()

                if let cb = self.firstLiveRenderCallback,
                   self.enabledProviders().allSatisfy({ self.snapshots[$0.provider] != nil }) {
                    self.firstLiveRenderCallback = nil
                    cb()
                }
            }
        }
    }

    private func recomputeAll(now: Int64) {
        var nextEval: [ProviderId: EvaluatedDisplay] = [:]
        var nextForecasts: [ProviderId: WeeklyPaceForecast] = [:]
        for cfg in preferences.providers {
            let snap = snapshots[cfg.provider] ?? .unavailable(cfg.provider, fetchedAt: 0, status: .unavailable, reason: "loading")
            nextEval[cfg.provider] = BloodBridge.shared.evaluateDisplay(
                snapshot: snap,
                config: cfg,
                now: now,
                staleAfter: BloodBridge.defaultStaleAfterSecs
            )
            if preferences.show_weekly_pace_chart, let forecast = weeklyForecast(for: cfg.provider, now: now) {
                nextForecasts[cfg.provider] = forecast
            }
        }
        evaluated = nextEval
        uiState = UIStateSnapshot(
            preferences: preferences,
            evaluated: nextEval,
            inFlight: inFlight,
            forecasts: nextForecasts,
            customAvatarRevision: IconAssets.shared.customAvatarRevision,
            nowEpoch: now
        )
    }

    private func handleTick() {
        guard !isSleeping else { return }
        let now = currentEpoch()
        recomputeAll(now: now)
        onUpdate?(uiState)
        for cfg in preferences.providers where cfg.enabled {
            let dueBySchedule = (nextFetchAt[cfg.provider] ?? 0) <= now
            let dueByReset = (evaluated[cfg.provider]?.needs_refresh ?? false) && ((nextFetchAt[cfg.provider] ?? 0) <= now + 15)
            if dueBySchedule || (dueByReset && (nextFetchAt[cfg.provider] ?? 0) <= now) {
                fetchProvider(cfg.provider, force: false)
            }
        }
        updateTickCadence()
    }

    private func updateTickCadence() {
        let needsFast = (popoverVisible && !popoverShowingSettings) || enabledProviders().contains(where: {
            evaluated[$0.provider]?.has_subminute_countdown == true
        })
        let targetInterval: TimeInterval = needsFast ? 1.0 : 30.0
        if let existing = tickTimer, abs(existing.timeInterval - targetInterval) < 0.1 {
            return
        }
        scheduleTickTimer(subsecondOrFast: needsFast)
    }

    private func scheduleTickTimer(subsecondOrFast: Bool) {
        tickTimer?.invalidate()
        let interval: TimeInterval = subsecondOrFast ? 1.0 : 30.0
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.handleTick()
        }
        timer.tolerance = subsecondOrFast ? 0.1 : 2.0
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func registerWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let sleepObs = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isSleeping = true
            CLILocator.terminateAllActive()
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isSleeping = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                self?.refreshAll(force: true)
            }
        }
        observers = [sleepObs, wakeObs]
    }

    private func currentEpoch() -> Int64 {
        Int64(Date().timeIntervalSince1970)
    }
}
