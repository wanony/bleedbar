import AppKit
import Foundation

struct SingleItemRenderOutput {
    let image: NSImage
    let width: CGFloat
    let accessibilityLabel: String
    let accessibilityValue: String
    let toolTip: String
}

final class AppearanceChangeGuard {
    private(set) var lastIsDark: Bool?
    private(set) var notificationsSeen: UInt64 = 0
    private(set) var redrawsTriggered: UInt64 = 0

    func seed(isDark: Bool) {
        lastIsDark = isDark
    }

    func shouldRedraw(isDark: Bool) -> Bool {
        notificationsSeen &+= 1
        if lastIsDark == isDark {
            return false
        }
        lastIsDark = isDark
        redrawsTriggered &+= 1
        return true
    }
}

// Renders a single provider (or empty fallback label) directly into a cached 2x Retina NSImage
// with zero child NSViews on NSStatusBarButton. Avoids AppKit's continuous _updateReplicants
// bitmap snapshot loop on macOS 27 and keeps idle CPU near 0%.
final class StatusBarRenderer {
    static let barHeight: CGFloat = 22.0

    private var lastCacheKey: String = ""
    private(set) var renderCount: UInt64 = 0

    func renderProviderIfNeeded(
        provider: ProviderId,
        state: UIStateSnapshot,
        appearance: NSAppearance,
        force: Bool = false
    ) -> SingleItemRenderOutput? {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let cfg = state.config(for: provider)
        let disp = state.evaluated[provider]
        let loading = state.inFlight.contains(provider)
        let key = makeProviderCacheKey(
            provider: provider,
            cfg: cfg,
            disp: disp,
            loading: loading,
            chibiPack: state.preferences.chibi_pack,
            customAvatarRevision: state.customAvatarRevision,
            isDark: isDark
        )
        if !force && key == lastCacheKey {
            return nil
        }
        lastCacheKey = key
        renderCount &+= 1

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let padX: CGFloat = 4.0
        let iconGap: CGFloat = 4.0

        var rendered: SingleItemRenderOutput!
        appearance.performAsCurrentDrawingAppearance {
            let text: String
            let color: NSColor
            let a11yValue: String
            if let d = disp {
                text = loading && d.windows.isEmpty ? "…" : d.menu_text
                if d.is_exhausted && !d.is_stale {
                    color = .systemRed
                } else if d.status == .authRequired {
                    color = .systemOrange
                } else if d.is_stale || d.status == .offline || d.status == .unavailable {
                    color = .secondaryLabelColor
                } else {
                    color = .labelColor
                }
                a11yValue = d.accessibility_value
            } else {
                text = loading ? "…" : "--"
                color = .secondaryLabelColor
                a11yValue = "\(provider.displayName): loading"
            }

            let iconSize: CGFloat = (cfg.icon_style == .chibi || cfg.icon_style == .custom) ? 17.0 : 16.0
            let rawIcon = IconAssets.shared.icon(
                for: provider,
                style: cfg.icon_style,
                pack: state.preferences.chibi_pack,
                size: iconSize,
                isDark: isDark
            )
            let tSize = text.size(withAttributes: [.font: font])
            let width = ceil(padX + iconSize + iconGap + tSize.width + padX)

            let image = self.drawRetinaImage(width: width, height: Self.barHeight) {
                let iconRect = NSRect(
                    x: padX,
                    y: floor((Self.barHeight - iconSize) * 0.5),
                    width: iconSize,
                    height: iconSize
                )
                if rawIcon.isTemplate {
                    let tinted = self.tintedTemplate(rawIcon, color: .labelColor)
                    tinted.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                } else {
                    rawIcon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                }

                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: color,
                ]
                let textOrigin = NSPoint(
                    x: padX + iconSize + iconGap,
                    y: floor((Self.barHeight - tSize.height) * 0.5) + 0.5
                )
                text.draw(at: textOrigin, withAttributes: attrs)
            }

            rendered = SingleItemRenderOutput(
                image: image,
                width: width,
                accessibilityLabel: "BleedBar \(provider.displayName)",
                accessibilityValue: a11yValue,
                toolTip: "\(provider.displayName) — \(a11yValue)"
            )
        }
        return rendered
    }

    func renderFallbackIfNeeded(
        appearance: NSAppearance,
        force: Bool = false
    ) -> SingleItemRenderOutput? {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let key = "fallback|\(isDark ? "D" : "L")"
        if !force && key == lastCacheKey {
            return nil
        }
        lastCacheKey = key
        renderCount &+= 1

        var rendered: SingleItemRenderOutput!
        appearance.performAsCurrentDrawingAppearance {
            let title = "BleedBar"
            let padX: CGFloat = 6.0
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.labelColor,
            ]
            let tSize = title.size(withAttributes: attrs)
            let width = ceil(tSize.width + padX * 2)
            let image = self.drawRetinaImage(width: width, height: Self.barHeight) {
                let y = floor((Self.barHeight - tSize.height) * 0.5)
                title.draw(at: NSPoint(x: padX, y: y), withAttributes: attrs)
            }
            rendered = SingleItemRenderOutput(
                image: image,
                width: width,
                accessibilityLabel: "BleedBar",
                accessibilityValue: "No providers enabled",
                toolTip: "BleedBar — click to open settings"
            )
        }
        return rendered
    }

    private func makeProviderCacheKey(
        provider: ProviderId,
        cfg: ProviderConfig,
        disp: EvaluatedDisplay?,
        loading: Bool,
        chibiPack: ChibiPack,
        customAvatarRevision: UInt64,
        isDark: Bool
    ) -> String {
        [
            provider.rawValue,
            isDark ? "D" : "L",
            chibiPack.rawValue,
            String(customAvatarRevision),
            cfg.icon_style.rawValue,
            disp?.menu_text ?? "--",
            disp?.status.rawValue ?? "none",
            (disp?.is_stale ?? true) ? "s" : "f",
            (disp?.is_exhausted ?? false) ? "x" : "o",
            loading ? "1" : "0",
        ].joined(separator: ":")
    }

    private func drawRetinaImage(width: CGFloat, height: CGFloat, _ drawBody: () -> Void) -> NSImage {
        let scale: CGFloat = 2.0
        let pxW = max(2, Int((width * scale).rounded()))
        let pxH = max(2, Int((height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSImage(size: NSSize(width: width, height: height))
        }
        rep.size = NSSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            // NSGraphicsContext(bitmapImageRep:) already maps logical `rep.size` to backing pixels.
            ctx.cgContext.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.imageInterpolation = .high
            drawBody()
            ctx.flushGraphics()
        }

        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        image.isTemplate = false
        return image
    }

    private func tintedTemplate(_ image: NSImage, color: NSColor) -> NSImage {
        let out = NSImage(size: image.size)
        out.lockFocus()
        let rect = NSRect(origin: .zero, size: image.size)
        image.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        out.unlockFocus()
        out.isTemplate = false
        return out
    }
}

// Pure click/toggle/switch router that handles macOS .transient popover close-before-action bounce.
final class PopoverToggleRouter {
    enum ClickAction: Equatable {
        case open(provider: ProviderId, settings: Bool)
        case close
    }

    private(set) var openProvider: ProviderId?
    private(set) var openSettings: Bool = false
    private var lastClosedProvider: ProviderId?
    private var lastClosedAt: CFAbsoluteTime = 0

    func recordDidClose(at now: CFAbsoluteTime) {
        if let current = openProvider {
            lastClosedProvider = current
            lastClosedAt = now
        }
        openProvider = nil
        openSettings = false
    }

    func markOpened(provider: ProviderId, settings: Bool) {
        openProvider = provider
        openSettings = settings
        lastClosedProvider = nil
    }

    func decideClick(target: ProviderId, settings: Bool, isCurrentlyShown: Bool, at now: CFAbsoluteTime) -> ClickAction {
        if isCurrentlyShown && !settings && openProvider == target {
            return .close
        }
        if !isCurrentlyShown && !settings && lastClosedProvider == target && (now - lastClosedAt) < 0.30 {
            lastClosedProvider = nil
            return .close
        }
        openProvider = target
        openSettings = settings
        lastClosedProvider = nil
        return .open(provider: target, settings: settings)
    }
}

// Manages one native NSStatusItem per enabled provider so clicks route by button identity
// with zero coordinate ambiguity, preserving configured order and visibility.
final class StatusBarCoordinator: NSObject {
    var onProviderAction: ((ProviderId?, NSStatusBarButton, Bool) -> Void)?

    private(set) var activeOrder: [ProviderId] = []
    private(set) var statusItems: [ProviderId: NSStatusItem] = [:]
    private(set) var fallbackItem: NSStatusItem?

    private var buttonToProvider: [ObjectIdentifier: ProviderId] = [:]
    private var renderers: [ProviderId: StatusBarRenderer] = [:]
    private var fallbackRenderer = StatusBarRenderer()
    private var appearanceGuards: [ObjectIdentifier: AppearanceChangeGuard] = [:]
    private var appearanceObservations: [NSKeyValueObservation] = []
    private var lastState: UIStateSnapshot?

    func button(for provider: ProviderId) -> NSStatusBarButton? {
        statusItems[provider]?.button
    }

    var fallbackButton: NSStatusBarButton? {
        fallbackItem?.button
    }

    func reconcile(state: UIStateSnapshot, force: Bool = false) {
        lastState = state
        let desiredOrder = state.enabledProviders().map { $0.provider }
        let needsRebuild = desiredOrder != activeOrder
            || (desiredOrder.isEmpty && fallbackItem == nil)
            || (!desiredOrder.isEmpty && fallbackItem != nil)

        if needsRebuild {
            rebuildItems(for: desiredOrder)
            updateAllItems(state: state, force: true)
        } else {
            updateAllItems(state: state, force: force)
        }
    }

    func cleanup() {
        for obs in appearanceObservations {
            obs.invalidate()
        }
        appearanceObservations.removeAll()
        appearanceGuards.removeAll()
        buttonToProvider.removeAll()
        for item in statusItems.values {
            NSStatusBar.system.removeStatusItem(item)
        }
        statusItems.removeAll()
        if let fb = fallbackItem {
            NSStatusBar.system.removeStatusItem(fb)
            fallbackItem = nil
        }
        activeOrder.removeAll()
    }

    private func rebuildItems(for desiredOrder: [ProviderId]) {
        cleanup()
        renderers.removeAll()
        fallbackRenderer = StatusBarRenderer()

        if desiredOrder.isEmpty {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            if let button = item.button {
                configure(button: button, provider: nil)
            }
            fallbackItem = item
            activeOrder = []
            return
        }

        // Insert right-to-left (without autosaveName) so items appear adjacent in exact desired left-to-right order.
        for provider in desiredOrder.reversed() {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            renderers[provider] = StatusBarRenderer()
            if let button = item.button {
                configure(button: button, provider: provider)
            }
            statusItems[provider] = item
        }
        activeOrder = desiredOrder
    }

    private func configure(button: NSStatusBarButton, provider: ProviderId?) {
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.title = ""
        button.target = self
        button.action = #selector(handleButtonAction(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel(provider.map { "BleedBar \($0.displayName)" } ?? "BleedBar")

        let id = ObjectIdentifier(button)
        if let provider = provider {
            buttonToProvider[id] = provider
        }

        let guardObj = AppearanceChangeGuard()
        let initialDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guardObj.seed(isDark: initialDark)
        appearanceGuards[id] = guardObj

        let obs = button.observe(\.effectiveAppearance, options: [.new]) { [weak self, weak button] _, _ in
            guard let self = self, let btn = button else { return }
            let nowDark = btn.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            guard let g = self.appearanceGuards[ObjectIdentifier(btn)], g.shouldRedraw(isDark: nowDark) else {
                return
            }
            DispatchQueue.main.async { [weak self, weak btn] in
                guard let self = self, let btn = btn, let state = self.lastState else { return }
                self.updateSingleButton(btn, state: state, force: false)
            }
        }
        appearanceObservations.append(obs)
    }

    private func updateAllItems(state: UIStateSnapshot, force: Bool) {
        if let fb = fallbackItem, let btn = fb.button {
            if let output = fallbackRenderer.renderFallbackIfNeeded(appearance: btn.effectiveAppearance, force: force) {
                apply(output: output, to: fb, button: btn)
            }
            return
        }
        for provider in activeOrder {
            guard let item = statusItems[provider],
                  let btn = item.button,
                  let renderer = renderers[provider]
            else { continue }
            if let output = renderer.renderProviderIfNeeded(
                provider: provider,
                state: state,
                appearance: btn.effectiveAppearance,
                force: force
            ) {
                apply(output: output, to: item, button: btn)
            }
        }
    }

    private func updateSingleButton(_ button: NSStatusBarButton, state: UIStateSnapshot, force: Bool) {
        if let provider = buttonToProvider[ObjectIdentifier(button)] {
            guard let item = statusItems[provider],
                  let renderer = renderers[provider],
                  let output = renderer.renderProviderIfNeeded(
                    provider: provider,
                    state: state,
                    appearance: button.effectiveAppearance,
                    force: force
                  )
            else { return }
            apply(output: output, to: item, button: button)
        } else if let fb = fallbackItem,
                  let output = fallbackRenderer.renderFallbackIfNeeded(appearance: button.effectiveAppearance, force: force) {
            apply(output: output, to: fb, button: button)
        }
    }

    private func apply(output: SingleItemRenderOutput, to item: NSStatusItem, button: NSStatusBarButton) {
        button.image = output.image
        item.length = output.width
        button.setAccessibilityLabel(output.accessibilityLabel)
        button.setAccessibilityValue(output.accessibilityValue)
        button.toolTip = output.toolTip
    }

    @objc private func handleButtonAction(_ sender: NSStatusBarButton) {
        let isRightClick = NSApp.currentEvent?.type == .rightMouseUp
        let provider = buttonToProvider[ObjectIdentifier(sender)]
        onProviderAction?(provider, sender, isRightClick)
    }
}
