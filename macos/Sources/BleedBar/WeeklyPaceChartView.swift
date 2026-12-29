import AppKit
import Foundation

// Tiny native CoreGraphics pace chart rendered only inside the expanded popover when opted in.
// No external graph libraries, no ML, no fabricated points.
final class WeeklyPaceChartView: NSView {
    private let forecast: WeeklyPaceForecast
    private let nowEpoch: Int64

    init(forecast: WeeklyPaceForecast, nowEpoch: Int64) {
        self.forecast = forecast
        self.nowEpoch = nowEpoch
        super.init(frame: NSRect(x: 0, y: 0, width: 308, height: 88))
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 88).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        bgPath.fill()

        let plot = NSRect(x: 34, y: 18, width: max(10, bounds.width - 44), height: max(10, bounds.height - 28))
        let startTs = forecast.week_start_epoch
        let endTs = max(startTs + 1, forecast.reset_epoch)
        let totalSpan = Double(endTs - startTs)

        func xPos(for epoch: Int64) -> CGFloat {
            let clamped = max(Double(startTs), min(Double(endTs), Double(epoch)))
            return plot.minX + CGFloat((clamped - Double(startTs)) / totalSpan) * plot.width
        }

        func yPos(for bps: UInt32) -> CGFloat {
            let frac = max(0.0, min(1.0, Double(bps) / 10000.0))
            return plot.minY + CGFloat(frac) * plot.height
        }

        // Subtle horizontal gridlines (0%, 50%, 100%).
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        for (bps, text) in [(UInt32(0), "0%"), (UInt32(5000), "50%"), (UInt32(10000), "100%")] {
            let y = floor(yPos(for: bps)) + 0.5
            let grid = NSBezierPath()
            grid.move(to: NSPoint(x: plot.minX, y: y))
            grid.line(to: NSPoint(x: plot.maxX, y: y))
            grid.lineWidth = 0.75
            NSColor.separatorColor.withAlphaComponent(0.45).setStroke()
            grid.stroke()

            let tSize = text.size(withAttributes: labelAttrs)
            text.draw(at: NSPoint(x: plot.minX - tSize.width - 4, y: y - tSize.height * 0.5), withAttributes: labelAttrs)
        }

        // Linear even-pace guide from (weekStart, 100%) to (reset, 0%).
        let guide = NSBezierPath()
        guide.move(to: NSPoint(x: plot.minX, y: plot.maxY))
        guide.line(to: NSPoint(x: plot.maxX, y: plot.minY))
        guide.setLineDash([2.5, 2.5], count: 2, phase: 0)
        guide.lineWidth = 1.0
        NSColor.tertiaryLabelColor.withAlphaComponent(0.7).setStroke()
        guide.stroke()

        // Current time marker.
        let nowX = xPos(for: nowEpoch)
        let nowLine = NSBezierPath()
        nowLine.move(to: NSPoint(x: nowX, y: plot.minY))
        nowLine.line(to: NSPoint(x: nowX, y: plot.maxY))
        nowLine.lineWidth = 0.75
        NSColor.secondaryLabelColor.withAlphaComponent(0.25).setStroke()
        nowLine.stroke()

        // Observed weekly remaining polyline (actual stored samples only).
        let pts = forecast.points
        if !pts.isEmpty {
            let lineColor: NSColor = {
                switch forecast.kind {
                case .projectedHit, .exhausted: return .systemOrange
                case .safeUntilReset: return .systemGreen
                case .collecting, .noDecline: return .controlAccentColor
                }
            }()
            let poly = NSBezierPath()
            poly.move(to: NSPoint(x: xPos(for: pts[0].ts), y: yPos(for: pts[0].remaining_bps)))
            for p in pts.dropFirst() {
                poly.line(to: NSPoint(x: xPos(for: p.ts), y: yPos(for: p.remaining_bps)))
            }
            poly.lineWidth = 1.75
            poly.lineJoinStyle = .round
            poly.lineCapStyle = .round
            lineColor.setStroke()
            poly.stroke()

            // Dot on latest observed point.
            if let last = pts.last {
                let cx = xPos(for: last.ts)
                let cy = yPos(for: last.remaining_bps)
                let dot = NSBezierPath(ovalIn: NSRect(x: cx - 2.5, y: cy - 2.5, width: 5, height: 5))
                lineColor.setFill()
                dot.fill()

                // Dashed projection line ONLY when sufficient contiguous data yields a pre-reset hit.
                if forecast.kind == .projectedHit, let hitEpoch = forecast.projected_hit_epoch {
                    let proj = NSBezierPath()
                    proj.move(to: NSPoint(x: cx, y: cy))
                    proj.line(to: NSPoint(x: xPos(for: hitEpoch), y: yPos(for: 0)))
                    proj.setLineDash([4.0, 3.0], count: 2, phase: 0)
                    proj.lineWidth = 1.4
                    NSColor.systemOrange.withAlphaComponent(0.85).setStroke()
                    proj.stroke()
                }
            }
        }

        // X-axis labels.
        let startStr = "Week start"
        startStr.draw(at: NSPoint(x: plot.minX, y: 3), withAttributes: labelAttrs)
        let endStr = "Reset"
        let endSize = endStr.size(withAttributes: labelAttrs)
        endStr.draw(at: NSPoint(x: plot.maxX - endSize.width, y: 3), withAttributes: labelAttrs)
    }
}
