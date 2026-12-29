import AppKit
import Foundation

struct SegmentLayout: Equatable {
    let provider: ProviderId
    let rect: NSRect
}

struct StatusBarRenderOutput {
    let image: NSImage
    let width: CGFloat
    let segments: [SegmentLayout]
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

// Renders the side-by-side status bar directly into a cached 2x Retina NSImage
// with zero child NSViews on NSStatusBarButton. Avoids AppKit's continuous
// _updateReplicants bitmap snapshot loop on macOS 27 and keeps idle CPU near 0%.
final class StatusBarRenderer {
    static let barHeight: CGFloat = 22.0

    private var lastCacheKey: String = ""
    private(set) var segments: [SegmentLayout] = []
    private(set) var renderCount: UInt64 = 0

    func renderIfNeeded(
        state: UIStateSnapshot,
        appearance: NSAppearance,
        force: Bool = false
    ) -> StatusBarRenderOutput? {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let enabled = state.enabledProviders()
        let key = makeCacheKey(state: state, enabled: enabled, isDark: isDark)

        if !force && key == lastCacheKey {
            return nil
        }
        lastCacheKey = key
        renderCount &+= 1

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let padX: CGFloat = 5.0
        let iconGap: CGFloat = 4.0
        let dividerWidth: CGFloat = 1.0
        let dividerGap: CGFloat = 5.0

        var rendered: StatusBarRenderOutput!
        appearance.performAsCurrentDrawingAppearance {
            if enabled.isEmpty {
                let title = "BleedBar"
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.labelColor,
                ]
                let tSize = title.size(withAttributes: attrs)
                let width = ceil(tSize.width + padX * 2 + 2)
                let image = self.drawRetinaImage(width: width, height: Self.barHeight) {
                    let y = floor((Self.barHeight - tSize.height) * 0.5)
                    title.draw(at: NSPoint(x: padX + 1, y: y), withAttributes: attrs)
                }
                self.segments = []
                rendered = StatusBarRenderOutput(
                    image: image,
                    width: width,
                    segments: [],
                    accessibilityValue: "No providers enabled",
                    toolTip: "BleedBar — click to open settings"
                )
                return
            }

            struct ItemPlan {
                let cfg: ProviderConfig
                let text: String
                let color: NSColor
                let icon: NSImage
                let iconSize: CGFloat
                let textSize: NSSize
                let segWidth: CGFloat
                let a11y: String
            }

            var plans: [ItemPlan] = []
            var totalWidth: CGFloat = 2.0

            for (idx, cfg) in enabled.enumerated() {
                let disp = state.evaluated[cfg.provider]
                let loading = state.inFlight.contains(cfg.provider)
                let text: String
                let color: NSColor
                let a11y: String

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
                    a11y = d.accessibility_value
                } else {
                    text = loading ? "…" : "--"
                    color = .secondaryLabelColor
                    a11y = "\(cfg.provider.displayName): loading"
                }

                let iconSize: CGFloat = (cfg.icon_style == .chibi || cfg.icon_style == .custom) ? 17.0 : 16.0
                let rawIcon = IconAssets.shared.icon(
                    for: cfg.provider,
                    style: cfg.icon_style,
                    pack: state.preferences.chibi_pack,
                    size: iconSize,
                    isDark: isDark
                )
                let tSize = text.size(withAttributes: [.font: font])
                let segW = ceil(padX + iconSize + iconGap + tSize.width + padX)
                if idx > 0 {
                    totalWidth += dividerGap + dividerWidth + dividerGap
                }
                totalWidth += segW
                plans.append(ItemPlan(
                    cfg: cfg,
                    text: text,
                    color: color,
                    icon: rawIcon,
                    iconSize: iconSize,
                    textSize: tSize,
                    segWidth: segW,
                    a11y: a11y
                ))
            }
            totalWidth = ceil(totalWidth + 2.0)

            var newSegments: [SegmentLayout] = []
            let image = self.drawRetinaImage(width: totalWidth, height: Self.barHeight) {
                var x: CGFloat = 2.0
                for (idx, plan) in plans.enumerated() {
                    if idx > 0 {
                        x += dividerGap
                        NSColor.tertiaryLabelColor.setFill()
                        NSRect(x: floor(x), y: 5.5, width: dividerWidth, height: 11.0).fill()
                        x += dividerWidth + dividerGap
                    }
                    let segRect = NSRect(x: x, y: 0, width: plan.segWidth, height: Self.barHeight)
                    newSegments.append(SegmentLayout(provider: plan.cfg.provider, rect: segRect))

                    let iconRect = NSRect(
                        x: x + padX,
                        y: floor((Self.barHeight - plan.iconSize) * 0.5),
                        width: plan.iconSize,
                        height: plan.iconSize
                    )
                    if plan.icon.isTemplate {
                        let tinted = self.tintedTemplate(plan.icon, color: .labelColor)
                        tinted.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                    } else {
                        plan.icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                    }

                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: plan.color,
                    ]
                    let textOrigin = NSPoint(
                        x: x + padX + plan.iconSize + iconGap,
                        y: floor((Self.barHeight - plan.textSize.height) * 0.5) + 0.5
                    )
                    plan.text.draw(at: textOrigin, withAttributes: attrs)
                    x += plan.segWidth
                }
            }

            self.segments = newSegments
            let summary = plans.map { $0.a11y }.joined(separator: " | ")
            rendered = StatusBarRenderOutput(
                image: image,
                width: totalWidth,
                segments: newSegments,
                accessibilityValue: summary,
                toolTip: summary
            )
        }
        return rendered
    }

    func segment(at point: NSPoint) -> SegmentLayout? {
        if let hit = segments.first(where: { $0.rect.contains(point) }) {
            return hit
        }
        return segments.min(by: { abs($0.rect.midX - point.x) < abs($1.rect.midX - point.x) })
    }

    private func makeCacheKey(state: UIStateSnapshot, enabled: [ProviderConfig], isDark: Bool) -> String {
        var parts: [String] = [
            isDark ? "D" : "L",
            state.preferences.chibi_pack.rawValue,
            String(state.customAvatarRevision),
        ]
        for cfg in enabled {
            let d = state.evaluated[cfg.provider]
            let loading = state.inFlight.contains(cfg.provider) ? "1" : "0"
            parts.append([
                cfg.provider.rawValue,
                cfg.icon_style.rawValue,
                d?.menu_text ?? "--",
                d?.status.rawValue ?? "none",
                (d?.is_stale ?? true) ? "s" : "f",
                (d?.is_exhausted ?? false) ? "x" : "o",
                loading,
            ].joined(separator: ":"))
        }
        return parts.joined(separator: "|")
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
