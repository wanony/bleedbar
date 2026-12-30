import AppKit
import Foundation

// Synthetic integration tests ONLY — never real personal account values or identities.
enum IntegrationTests {
    private static func expect(_ condition: Bool, _ label: String, failures: inout [String]) {
        if !condition {
            failures.append(label)
        }
    }

    static func runAll() -> Int32 {
        var failures: [String] = []
        let bridge = BloodBridge.shared

        // 1. Blood C ABI basics
        expect(bridge.abiVersion() == 1, "abi_version == 1", failures: &failures)
        expect(bridge.formatCountdown(now: 100, resetEpoch: 3760) == "1h1m", "countdown 1h1m", failures: &failures)
        expect(bridge.formatCountdown(now: 100, resetEpoch: 100) == "due", "countdown due", failures: &failures)

        // 2. AG normalization (synthetic, drops 3p-* and PII)
        let agJSON = #"{"status":"SUCCESS","response":"SYNTH_DROP","command":{"name":"usage","data":{"groups":[{"buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.25,"reset_time":"2026-12-28T21:39:30Z"},{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.75,"reset_time":"2027-01-03T19:22:32Z"}]},{"buckets":[{"id":"3p-5h","window":"5h","remaining_fraction":0.0}]}]}}}"#
        let now: Int64 = 1798482152
        if case .success(let agSnap) = bridge.normalizeAg(raw: Data(agJSON.utf8), fetchedAt: now) {
            expect(agSnap.windows.count == 2, "ag keeps 2 gemini windows", failures: &failures)
            expect(agSnap.windows.first?.label == "5h", "ag short window first", failures: &failures)
            expect(agSnap.windows.first?.remaining_bps == 2500, "ag 5h bps == 2500", failures: &failures)

            let compact = bridge.evaluateDisplay(snapshot: agSnap, config: .defaultConfig(.ag), now: now)
            expect(compact.menu_text == "25% 3h16m", "ag compact text", failures: &failures)

            let freshEdge = bridge.evaluateDisplay(snapshot: agSnap, config: .defaultConfig(.ag), now: now + 300)
            expect(!freshEdge.is_stale, "300s is fresh", failures: &failures)
            let stale = bridge.evaluateDisplay(snapshot: agSnap, config: .defaultConfig(.ag), now: now + 301)
            expect(stale.is_stale && stale.menu_text.hasPrefix("~"), "301s is stale with ~", failures: &failures)

            let resetDue = bridge.evaluateDisplay(snapshot: agSnap, config: .defaultConfig(.ag), now: 1798493970, staleAfter: 99999)
            expect(resetDue.status == .resetPending && resetDue.needs_refresh, "reset boundary transition", failures: &failures)

            let bothCfg = ProviderConfig(
                provider: .ag, enabled: true, display_mode: .bothWindows,
                show_short_window: true, show_weekly_window: true, show_percent: true, show_countdown: true, icon_style: .logo
            )
            let both = bridge.evaluateDisplay(snapshot: agSnap, config: bothCfg, now: now)
            expect(both.menu_text == "5h 25% · 7d 75%", "ag both windows text", failures: &failures)
        } else {
            failures.append("ag synthetic normalization failed")
        }

        // 3. Codex normalization & PII strip
        let cxJSON = #"{"jsonrpc":"2.0","id":2,"result":{"accountId":"SYNTH_PII","ordinaryUsageAllowed":true,"rateLimits":{"primary":{"usedPercent":40,"windowDurationMins":300,"resetsAt":1798493970},"credits":{"balance":"123.45"}}}}"#
        if case .success(let cxSnap) = bridge.normalizeCodex(raw: Data(cxJSON.utf8), fetchedAt: now) {
            expect(cxSnap.windows.count == 1, "codex 1 window", failures: &failures)
            expect(cxSnap.windows.first?.remaining_bps == 6000, "codex 60% left", failures: &failures)
            if let encoded = try? JSONEncoder().encode(cxSnap), let str = String(data: encoded, encoding: .utf8) {
                expect(!str.contains("SYNTH_PII") && !str.contains("123.45"), "codex strips PII", failures: &failures)
            }
        } else {
            failures.append("codex synthetic normalization failed")
        }

        // 4. Unsupported provider rejection
        let badPrefs = #"{"providers":[{"provider":"claude","enabled":true},{"provider":"Ag","enabled":true,"icon_style":"Custom"}]}"#
        let normPrefs = bridge.normalizePreferences(raw: Data(badPrefs.utf8))
        expect(normPrefs.providers.count == 2, "prefs keeps only codex/ag", failures: &failures)
        expect(normPrefs.providers[0].provider == .ag && normPrefs.providers[0].icon_style == .custom, "prefs preserves ag order & custom icon", failures: &failures)
        expect(normPrefs.providers[1].provider == .codex && !normPrefs.providers[1].enabled, "prefs marks omitted codex disabled", failures: &failures)

        // 5. PreferencesStore persistence, reorder, remove & re-add
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("bleedbar-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = PreferencesStore(fileURL: tmpDir.appendingPathComponent("preferences.json"))
        let histStore = WeeklyHistoryStore(fileURL: tmpDir.appendingPathComponent("history.json"))
        let controller = QuotaController(store: store, historyStore: histStore)
        expect(controller.preferences.providers.map { $0.provider } == [.codex, .ag], "default order codex then ag", failures: &failures)

        controller.moveProvider(.ag, delta: -1)
        expect(controller.preferences.providers.map { $0.provider } == [.ag, .codex], "reordered ag before codex", failures: &failures)
        controller.setProviderEnabled(.codex, enabled: false)
        expect(controller.enabledProviders().map { $0.provider } == [.ag], "codex removed", failures: &failures)

        let reloaded = PreferencesStore(fileURL: tmpDir.appendingPathComponent("preferences.json")).load()
        expect(reloaded.providers.map { $0.provider } == [.ag, .codex], "order persisted", failures: &failures)
        expect(!reloaded.providers[1].enabled, "disabled persisted", failures: &failures)

        controller.setProviderEnabled(.codex, enabled: true)
        expect(controller.enabledProviders().count == 2, "codex re-added", failures: &failures)

        // 6. Custom local avatar import (in-memory synthetic 32x32 PNG -> 64x64 saved PNG)
        let avatarDir = tmpDir.appendingPathComponent("avatars")
        let srcPNG = tmpDir.appendingPathComponent("src.png")
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.systemBlue.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: 32, height: 32)).fill()
            NSGraphicsContext.restoreGraphicsState()
            if let png = rep.representation(using: .png, properties: [:]) {
                try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                try? png.write(to: srcPNG)
                let ok = IconAssets.shared.importCustomAvatar(from: srcPNG, for: .codex, baseDir: avatarDir)
                expect(ok, "custom avatar import ok", failures: &failures)
                expect(IconAssets.shared.hasCustomAvatar(for: .codex, baseDir: avatarDir), "custom avatar exists", failures: &failures)
                let loaded = IconAssets.shared.loadCustomAvatar(provider: .codex, size: 18, baseDir: avatarDir)
                expect(loaded != nil && loaded!.size.width == 18, "custom avatar loaded 18pt", failures: &failures)
            } else {
                failures.append("failed to generate synthetic png")
            }
        }

        // 7. Optional local T3 chibi frame-0 crop check (passes gracefully if absent)
        let packs = IconAssets.shared.availableChibiPacks()
        if let firstPack = packs.first {
            let chibiCx = IconAssets.shared.loadChibiFrame0(provider: .codex, pack: firstPack, size: 18)
            let chibiAg = IconAssets.shared.loadChibiFrame0(provider: .ag, pack: firstPack, size: 18)
            expect(chibiCx != nil && chibiAg != nil, "local t3 chibi crop works", failures: &failures)
        }

        // 8. Preserved brand logo loading (temp dir, zero CodexBar dependency) + fallback mode check
        let brandDir = tmpDir.appendingPathComponent("provider-logos")
        let cxBrandSrc = tmpDir.appendingPathComponent("src.png")
        let copiedBrandURL = IconAssets.shared.preservedBrandLogoURL(for: .codex, baseDir: brandDir)
        try? FileManager.default.createDirectory(at: brandDir, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: cxBrandSrc, to: copiedBrandURL)
        expect(IconAssets.shared.hasPreservedBrandLogo(for: .codex, baseDir: brandDir), "preserved codex brand logo detected", failures: &failures)
        let loadedBrand = IconAssets.shared.loadPreservedBrandLogo(provider: .codex, size: 16, baseDir: brandDir)
        expect(loadedBrand != nil && loadedBrand!.size.width == 16 && !loadedBrand!.isTemplate, "preserved codex logo loaded 16pt color", failures: &failures)

        IconAssets.shared.forceFallbackLogos = true
        let fbCx = IconAssets.shared.icon(for: .codex, style: .logo, pack: .standard, size: 16, isDark: true)
        expect(fbCx.isTemplate, "fallback logo mode returns template badge", failures: &failures)
        IconAssets.shared.forceFallbackLogos = false
        IconAssets.shared.invalidateCache()

        let darkCx = IconAssets.shared.icon(for: .codex, style: .logo, pack: .standard, size: 16, isDark: true)
        let lightCx = IconAssets.shared.icon(for: .codex, style: .logo, pack: .standard, size: 16, isDark: false)
        let darkAg = IconAssets.shared.icon(for: .ag, style: .logo, pack: .standard, size: 16, isDark: true)
        expect(darkCx.size.width == 16 && lightCx.size.width == 16 && darkAg.size.width == 16, "logo icons sized 16pt", failures: &failures)

        // 9. Per-provider StatusBarRenderer, PopoverToggleRouter, StatusBarCoordinator & PopoverViewController
        // Reset order to [codex, ag] after test 5 swapped them.
        if controller.preferences.providers.first?.provider == .ag {
            controller.moveProvider(.codex, delta: -1)
        }
        let cxRenderer = StatusBarRenderer()
        let agRenderer = StatusBarRenderer()
        let darkAppearance = NSAppearance(named: .darkAqua) ?? .currentDrawing()
        let lightAppearance = NSAppearance(named: .aqua) ?? .currentDrawing()

        let cxOut = cxRenderer.renderProviderIfNeeded(provider: .codex, state: controller.uiState, appearance: darkAppearance, force: false)
        let agOut = agRenderer.renderProviderIfNeeded(provider: .ag, state: controller.uiState, appearance: darkAppearance, force: false)
        expect(cxOut != nil && cxOut!.width > 0 && cxOut!.accessibilityLabel == "BleedBar Codex", "codex status item renders with label", failures: &failures)
        expect(agOut != nil && agOut!.width > 0 && agOut!.accessibilityLabel == "BleedBar Antigravity", "ag status item renders with label", failures: &failures)
        expect(cxRenderer.renderProviderIfNeeded(provider: .codex, state: controller.uiState, appearance: darkAppearance, force: false) == nil, "unchanged codex hits cache", failures: &failures)
        expect(cxRenderer.renderProviderIfNeeded(provider: .codex, state: controller.uiState, appearance: lightAppearance, force: false) != nil, "appearance change invalidates codex cache", failures: &failures)
        let fbOut = StatusBarRenderer().renderFallbackIfNeeded(appearance: darkAppearance, force: false)
        expect(fbOut != nil && fbOut!.accessibilityLabel == "BleedBar" && fbOut!.width > 0, "fallback item renders", failures: &failures)

        // 9a. PopoverToggleRouter click, switch, and transient-dismiss debounce checks
        let router = PopoverToggleRouter()
        expect(router.decideClick(target: .codex, settings: false, isCurrentlyShown: false, at: 10.0) == .open(provider: .codex, settings: false), "first click opens codex", failures: &failures)
        expect(router.decideClick(target: .ag, settings: false, isCurrentlyShown: true, at: 10.5) == .open(provider: .ag, settings: false), "clicking ag while codex open switches to ag", failures: &failures)
        expect(router.decideClick(target: .ag, settings: false, isCurrentlyShown: true, at: 11.0) == .close, "clicking ag again closes", failures: &failures)
        router.recordDidClose(at: 12.0)
        expect(router.decideClick(target: .ag, settings: false, isCurrentlyShown: false, at: 12.1) == .close, "transient bounce on ag does not reopen", failures: &failures)
        expect(router.decideClick(target: .codex, settings: false, isCurrentlyShown: false, at: 12.15) == .open(provider: .codex, settings: false), "clicking codex after ag close opens codex", failures: &failures)

        // 9b. StatusBarCoordinator: separate NSStatusItems, reorder, hide one, hide both, restore
        let coordinator = StatusBarCoordinator()
        defer { coordinator.cleanup() }
        coordinator.reconcile(state: controller.uiState, force: true)
        expect(coordinator.activeOrder == [.codex, .ag], "coordinator initial order [codex, ag]", failures: &failures)
        let cxBtn = coordinator.button(for: .codex)
        let agBtn = coordinator.button(for: .ag)
        expect(cxBtn != nil && agBtn != nil && cxBtn !== agBtn, "two distinct NSStatusItem buttons", failures: &failures)
        expect(cxBtn?.accessibilityLabel() == "BleedBar Codex" && agBtn?.accessibilityLabel() == "BleedBar Antigravity", "distinct button accessibility labels", failures: &failures)
        expect(coordinator.fallbackButton == nil, "no fallback button when providers enabled", failures: &failures)

        controller.moveProvider(.ag, delta: -1)
        coordinator.reconcile(state: controller.uiState, force: false)
        expect(coordinator.activeOrder == [.ag, .codex], "coordinator reflects reorder [ag, codex]", failures: &failures)
        controller.moveProvider(.ag, delta: 1)

        controller.setProviderEnabled(.codex, enabled: false)
        coordinator.reconcile(state: controller.uiState, force: false)
        expect(coordinator.activeOrder == [.ag] && coordinator.button(for: .codex) == nil && coordinator.button(for: .ag) != nil, "hiding codex leaves only ag item", failures: &failures)

        controller.setProviderEnabled(.ag, enabled: false)
        coordinator.reconcile(state: controller.uiState, force: false)
        expect(coordinator.activeOrder.isEmpty && coordinator.fallbackButton != nil, "hiding both shows fallback item", failures: &failures)

        controller.setProviderEnabled(.codex, enabled: true)
        controller.setProviderEnabled(.ag, enabled: true)
        coordinator.reconcile(state: controller.uiState, force: false)
        expect(coordinator.activeOrder == [.codex, .ag] && coordinator.fallbackButton == nil, "re-enabling both restores two items", failures: &failures)

        let vc = PopoverViewController(controller: controller)
        _ = vc.view
        vc.show(provider: .codex, settings: false, state: controller.uiState)
        expect(vc.preferredContentSize.height > 100, "codex detail popover sized", failures: &failures)
        vc.show(provider: .ag, settings: false, state: controller.uiState)
        expect(vc.preferredContentSize.height > 100, "ag detail popover sized", failures: &failures)
        vc.show(provider: .ag, settings: true, state: controller.uiState)
        expect(vc.preferredContentSize.height > 180, "settings popover sized", failures: &failures)

        // 9c. Appearance redraw-loop guard, Settings stability & tick cadence regression checks
        let guardChecker = AppearanceChangeGuard()
        let loopRenderer = StatusBarRenderer()
        let baseState = controller.uiState
        for _ in 0..<50 {
            if guardChecker.shouldRedraw(isDark: true) {
                _ = loopRenderer.renderProviderIfNeeded(provider: .codex, state: baseState, appearance: darkAppearance, force: false)
            }
        }
        expect(guardChecker.notificationsSeen == 50 && guardChecker.redrawsTriggered == 1 && loopRenderer.renderCount == 1, "50 same-appearance notifications render once", failures: &failures)
        for _ in 0..<10 {
            if guardChecker.shouldRedraw(isDark: false) {
                _ = loopRenderer.renderProviderIfNeeded(provider: .codex, state: baseState, appearance: lightAppearance, force: false)
            }
        }
        expect(guardChecker.redrawsTriggered == 2 && loopRenderer.renderCount == 2, "light toggle renders once", failures: &failures)
        if guardChecker.shouldRedraw(isDark: true) {
            _ = loopRenderer.renderProviderIfNeeded(provider: .codex, state: baseState, appearance: darkAppearance, force: false)
        }
        expect(guardChecker.redrawsTriggered == 3 && loopRenderer.renderCount == 3, "dark toggle renders once", failures: &failures)

        let rebuildsBefore = vc.rebuildCount
        for tick in 1...5 {
            var fakeEval = baseState.evaluated
            if let old = fakeEval[.ag] {
                fakeEval[.ag] = EvaluatedDisplay(
                    provider: old.provider, status: old.status, menu_text: old.menu_text,
                    accessibility_value: old.accessibility_value, is_stale: old.is_stale,
                    is_exhausted: old.is_exhausted, needs_refresh: old.needs_refresh,
                    has_subminute_countdown: old.has_subminute_countdown,
                    last_sync_age: "\(tick)s ago", reason: old.reason, windows: old.windows
                )
            }
            let tickState = UIStateSnapshot(
                preferences: baseState.preferences, evaluated: fakeEval,
                inFlight: baseState.inFlight, forecasts: baseState.forecasts,
                customAvatarRevision: baseState.customAvatarRevision,
                nowEpoch: baseState.nowEpoch + Int64(tick)
            )
            vc.apply(state: tickState, force: false)
        }
        expect(vc.rebuildCount == rebuildsBefore, "timer ticks do not rebuild Settings view", failures: &failures)
        controller.stop()
        let cleanupDeadline = Date().addingTimeInterval(2.0)
        while CLILocator.activeProcessCount() > 0 && Date() < cleanupDeadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        expect(CLILocator.activeProcessCount() == 0, "no leaked helper processes", failures: &failures)
        controller.setPopoverMode(visible: false, showingSettings: false)
        expect(controller.currentTickInterval == 30.0, "closed popover uses 30s tick", failures: &failures)
        controller.setPopoverMode(visible: true, showingSettings: true)
        expect(controller.currentTickInterval == 30.0, "settings popover keeps 30s tick", failures: &failures)
        controller.setPopoverMode(visible: true, showingSettings: false)
        expect(controller.currentTickInterval == 1.0, "detail popover uses 1s tick", failures: &failures)
        controller.setPopoverMode(visible: false, showingSettings: false)

        // 10. Weekly history persistence, forecast states, and WeeklyPaceChartView rendering
        let reset: Int64 = 1800000000
        let t0 = reset - 200000
        let mkSnap: (Int64, UInt32) -> ProviderSnapshot = { ts, bps in
            ProviderSnapshot(
                provider: .ag, fetched_at: ts, status: .fresh,
                windows: [QuotaWindow(kind: .weekly, label: "weekly", duration_mins: 10080, remaining_bps: bps, reset_epoch: reset)],
                ordinary_usage_allowed: nil, limit_reached: false, reason: ""
            )
        }
        histStore.record(snapshot: mkSnap(t0, 8000))
        histStore.record(snapshot: mkSnap(t0 + 900, 7500))
        histStore.record(snapshot: mkSnap(t0 + 1800, 7000))
        let fCollecting = bridge.evaluateWeeklyPace(history: histStore.history(for: .ag), now: t0 + 1800, currentResetEpoch: reset, currentRemainingBps: 7000)
        expect(fCollecting?.kind == .collecting, "3 samples stays Collecting", failures: &failures)
        histStore.record(snapshot: mkSnap(t0 + 2700, 6500))
        let reloadedHist = WeeklyHistoryStore(fileURL: tmpDir.appendingPathComponent("history.json")).history(for: .ag)
        expect(reloadedHist.samples.count == 4, "history persisted 4 samples", failures: &failures)
        let fHit = bridge.evaluateWeeklyPace(history: reloadedHist, now: t0 + 2700, currentResetEpoch: reset, currentRemainingBps: 6500)
        expect(fHit?.kind == .projectedHit && fHit?.projected_hit_epoch == t0 + 14400, "4 samples projects hit", failures: &failures)
        if let f = fHit {
            let chart = WeeklyPaceChartView(forecast: f, nowEpoch: t0 + 2700)
            chart.frame = NSRect(x: 0, y: 0, width: 308, height: 88)
            chart.displayIfNeeded()
        }

        let cxPreserved = IconAssets.shared.hasPreservedBrandLogo(for: .codex)
        let agPreserved = IconAssets.shared.hasPreservedBrandLogo(for: .ag)
        let cxInstalled = IconAssets.shared.hasInstalledAppIcon(for: .codex)
        let agInstalled = IconAssets.shared.hasInstalledAppIcon(for: .ag)
        if failures.isEmpty {
            print("INTEGRATION_TESTS: OK (preserved_logos=codex:\(cxPreserved),ag:\(agPreserved) chibi_packs_detected=\(packs.count) installed_icons=codex:\(cxInstalled),ag:\(agInstalled))")
            return 0
        }
        for f in failures {
            print("INTEGRATION_FAIL: \(f)")
        }
        return 1
    }
}
