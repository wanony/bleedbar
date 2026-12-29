import AppKit
import Foundation

// Renders privacy-safe preview PNGs using strictly synthetic demo quota data.
// Never invokes live CLIs or reads personal accounts/history.
enum PreviewRenderer {
    static func render(to outDir: URL, fallbackLogos: Bool) -> Int32 {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch {
            print("PREVIEW_ERROR: cannot create output directory")
            return 1
        }

        let prevFallback = IconAssets.shared.forceFallbackLogos
        IconAssets.shared.forceFallbackLogos = fallbackLogos
        IconAssets.shared.invalidateCache()
        defer {
            IconAssets.shared.forceFallbackLogos = prevFallback
            IconAssets.shared.invalidateCache()
        }

        let tmpDir = fm.temporaryDirectory.appendingPathComponent("bleedbar-preview-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmpDir) }
        let store = PreferencesStore(fileURL: tmpDir.appendingPathComponent("preferences.json"))
        let histStore = WeeklyHistoryStore(fileURL: tmpDir.appendingPathComponent("history.json"))

        var prefs = Preferences.defaults()
        prefs.show_weekly_pace_chart = true
        store.save(prefs)

        let controller = QuotaController(store: store, historyStore: histStore)
        let now: Int64 = Int64(Date().timeIntervalSince1970)

        let codexSnap = ProviderSnapshot(
            provider: .codex,
            fetched_at: now - 14,
            status: .fresh,
            windows: [
                QuotaWindow(kind: .short5h, label: "5h", duration_mins: 300, remaining_bps: 6800, reset_epoch: now + 9120),
                QuotaWindow(kind: .weekly, label: "weekly", duration_mins: 10080, remaining_bps: 7400, reset_epoch: now + 410400),
            ],
            ordinary_usage_allowed: true,
            limit_reached: false,
            reason: ""
        )
        let agReset = now + 266400
        let agSnap = ProviderSnapshot(
            provider: .ag,
            fetched_at: now - 18,
            status: .fresh,
            windows: [
                QuotaWindow(kind: .short5h, label: "5h", duration_mins: 300, remaining_bps: 10000, reset_epoch: now + 14400),
                QuotaWindow(kind: .weekly, label: "weekly", duration_mins: 10080, remaining_bps: 4600, reset_epoch: agReset),
            ],
            ordinary_usage_allowed: nil,
            limit_reached: false,
            reason: ""
        )

        // Synthetic weekly curve purely for chart preview.
        let syntheticSeries: [(Int64, UInt32)] = [
            (now - 172800, 9600),
            (now - 129600, 8800),
            (now - 86400, 7400),
            (now - 14400, 5600),
            (now - 7200, 5100),
            (now - 3600, 4850),
            (now - 18, 4600),
        ]
        for (ts, bps) in syntheticSeries {
            histStore.record(snapshot: ProviderSnapshot(
                provider: .ag, fetched_at: ts, status: .fresh,
                windows: [QuotaWindow(kind: .weekly, label: "weekly", duration_mins: 10080, remaining_bps: bps, reset_epoch: agReset)],
                ordinary_usage_allowed: nil, limit_reached: false, reason: ""
            ))
        }

        let codexEval = BloodBridge.shared.evaluateDisplay(snapshot: codexSnap, config: prefs.providers[0], now: now)
        let agEval = BloodBridge.shared.evaluateDisplay(snapshot: agSnap, config: prefs.providers[1], now: now)
        let agForecast = BloodBridge.shared.evaluateWeeklyPace(
            history: histStore.history(for: .ag),
            now: now,
            currentResetEpoch: agReset,
            currentRemainingBps: 4600
        )

        var forecasts: [ProviderId: WeeklyPaceForecast] = [:]
        if let f = agForecast { forecasts[.ag] = f }

        let state = UIStateSnapshot(
            preferences: prefs,
            evaluated: [.codex: codexEval, .ag: agEval],
            inFlight: [],
            forecasts: forecasts,
            customAvatarRevision: IconAssets.shared.customAvatarRevision,
            nowEpoch: now
        )

        let darkApp = NSAppearance(named: .darkAqua) ?? .currentDrawing()
        let lightApp = NSAppearance(named: .aqua) ?? .currentDrawing()

        let renderer = StatusBarRenderer()
        guard let darkBar = renderer.renderIfNeeded(state: state, appearance: darkApp, force: true),
              let lightBar = renderer.renderIfNeeded(state: state, appearance: lightApp, force: true)
        else {
            print("PREVIEW_ERROR: status bar render failed")
            return 1
        }

        // 1. Dark/Light menu bar strip comparison.
        let stripW = max(darkBar.width, lightBar.width) + 120
        let stripH: CGFloat = 112
        let stripRep = makeCanvas(width: stripW, height: stripH) {
            NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1.0).setFill()
            NSRect(x: 0, y: stripH / 2, width: stripW, height: stripH / 2).fill()
            NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1.0).setFill()
            NSRect(x: 0, y: 0, width: stripW, height: stripH / 2).fill()

            let lblFont = NSFont.systemFont(ofSize: 10, weight: .medium)
            "Dark menu bar".draw(
                at: NSPoint(x: 16, y: stripH * 0.75 - 6),
                withAttributes: [.font: lblFont, .foregroundColor: NSColor(white: 1.0, alpha: 0.65)]
            )
            "Light menu bar".draw(
                at: NSPoint(x: 16, y: stripH * 0.25 - 6),
                withAttributes: [.font: lblFont, .foregroundColor: NSColor(white: 0.0, alpha: 0.55)]
            )

            let barPillDark = NSRect(x: stripW - darkBar.width - 20, y: stripH * 0.75 - 12, width: darkBar.width + 8, height: 24)
            NSColor(white: 1.0, alpha: 0.09).setFill()
            NSBezierPath(roundedRect: barPillDark, xRadius: 5, yRadius: 5).fill()
            darkBar.image.draw(in: NSRect(x: barPillDark.minX + 4, y: barPillDark.minY + 1, width: darkBar.width, height: 22))

            let barPillLight = NSRect(x: stripW - lightBar.width - 20, y: stripH * 0.25 - 12, width: lightBar.width + 8, height: 24)
            NSColor(white: 0.0, alpha: 0.06).setFill()
            NSBezierPath(roundedRect: barPillLight, xRadius: 5, yRadius: 5).fill()
            lightBar.image.draw(in: NSRect(x: barPillLight.minX + 4, y: barPillLight.minY + 1, width: lightBar.width, height: 22))
        }
        writePNG(stripRep, to: outDir.appendingPathComponent("menubar-strip.png"))

        // 2. Real popover snapshots (Detail + Settings) in Dark appearance.
        let detailVC = PopoverViewController(controller: controller)
        let detailView = detailVC.view
        detailView.appearance = darkApp
        detailVC.show(provider: .ag, settings: false, state: state)
        let detailSize = detailVC.preferredContentSize
        detailView.frame = NSRect(origin: .zero, size: detailSize)
        detailView.layoutSubtreeIfNeeded()
        let detailRep = captureView(detailView, size: detailSize, appearance: darkApp, backdrop: NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 1.0))
        writePNG(detailRep, to: outDir.appendingPathComponent("popover-detail.png"))

        let settingsVC = PopoverViewController(controller: controller)
        let settingsView = settingsVC.view
        settingsView.appearance = darkApp
        settingsVC.show(provider: .codex, settings: true, state: state)
        let settingsSize = settingsVC.preferredContentSize
        settingsView.frame = NSRect(origin: .zero, size: settingsSize)
        settingsView.layoutSubtreeIfNeeded()
        let settingsRep = captureView(settingsView, size: settingsSize, appearance: darkApp, backdrop: NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 1.0))

        // 3. Combined showcase PNG.
        let pad: CGFloat = 24
        let gap: CGFloat = 20
        let popoversW = detailSize.width + gap + settingsSize.width
        let showcaseW = max(stripW + pad * 2, popoversW + pad * 2)
        let popoversH = max(detailSize.height, settingsSize.height)
        let showcaseH = pad + stripH + gap + popoversH + pad + 26

        let showcase = makeCanvas(width: showcaseW, height: showcaseH) {
            NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0).setFill()
            NSRect(x: 0, y: 0, width: showcaseW, height: showcaseH).fill()

            let tagFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            let caption = fallbackLogos
                ? "BleedBar preview · synthetic demo data · built-in fallback marks"
                : "BleedBar local preview · synthetic demo data · preserved local brand logos"
            caption.draw(
                at: NSPoint(x: pad, y: 10),
                withAttributes: [.font: tagFont, .foregroundColor: NSColor(white: 1.0, alpha: 0.45)]
            )

            let stripX = (showcaseW - stripW) * 0.5
            let stripY = showcaseH - pad - stripH
            let stripRect = NSRect(x: stripX, y: stripY, width: stripW, height: stripH)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: stripRect, xRadius: 10, yRadius: 10).addClip()
            drawRep(stripRep, in: stripRect)
            NSGraphicsContext.restoreGraphicsState()
            NSColor(white: 1.0, alpha: 0.12).setStroke()
            let stripBorder = NSBezierPath(roundedRect: stripRect, xRadius: 10, yRadius: 10)
            stripBorder.lineWidth = 1
            stripBorder.stroke()

            let popStartX = (showcaseW - popoversW) * 0.5
            let detailRect = NSRect(x: popStartX, y: stripY - gap - detailSize.height, width: detailSize.width, height: detailSize.height)
            let settingsRect = NSRect(x: detailRect.maxX + gap, y: stripY - gap - settingsSize.height, width: settingsSize.width, height: settingsSize.height)

            for (rep, r) in [(detailRep, detailRect), (settingsRep, settingsRect)] {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).addClip()
                drawRep(rep, in: r)
                NSGraphicsContext.restoreGraphicsState()
                NSColor(white: 1.0, alpha: 0.14).setStroke()
                let border = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
                border.lineWidth = 1
                border.stroke()
            }
        }
        writePNG(showcase, to: outDir.appendingPathComponent("bleedbar-preview.png"))
        print("PREVIEW_RENDER: OK dir=\(outDir.lastPathComponent) fallback_logos=\(fallbackLogos)")
        return 0
    }

    private static func makeCanvas(width: CGFloat, height: CGFloat, _ body: () -> Void) -> NSBitmapImageRep {
        let scale: CGFloat = 2.0
        let pxW = max(2, Int((width * scale).rounded()))
        let pxH = max(2, Int((height * scale).rounded()))
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pxW, pixelsHigh: pxH,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            // NSGraphicsContext(bitmapImageRep:) already maps logical `rep.size` to backing pixels.
            ctx.imageInterpolation = .high
            body()
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private static func drawRep(_ rep: NSBitmapImageRep, in rect: NSRect) {
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        img.draw(in: rect)
    }

    private static func captureView(_ view: NSView, size: NSSize, appearance: NSAppearance, backdrop: NSColor) -> NSBitmapImageRep {
        let scale: CGFloat = 2.0
        let pxW = max(2, Int((size.width * scale).rounded()))
        let pxH = max(2, Int((size.height * scale).rounded()))
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pxW, pixelsHigh: pxH,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.size = size
        appearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: rep)
        }
        // Composite backdrop behind translucent NSVisualEffectView output.
        return makeCanvas(width: size.width, height: size.height) {
            backdrop.setFill()
            NSRect(origin: .zero, size: size).fill()
            drawRep(rep, in: NSRect(origin: .zero, size: size))
        }
    }

    private static func writePNG(_ rep: NSBitmapImageRep, to url: URL) {
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
