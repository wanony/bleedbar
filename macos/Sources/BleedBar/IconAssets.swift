import AppKit
import CoreGraphics
import Foundation

// Provider icons here are minimal local geometric marks for private personal use.
// If redistributed publicly later, verify trademark/brand attribution guidelines
// for OpenAI/Codex and Google/Antigravity logos and any chibi mascot art.
final class IconAssets {
    static let shared = IconAssets()

    private var cache: [String: NSImage] = [:]
    private let lock = NSLock()

    private init() {}

    func icon(for provider: ProviderId, style: IconStyle, pack: ChibiPack, size: CGFloat) -> NSImage {
        let pxKey = "\(provider.rawValue)-\(style.rawValue)-\(pack.rawValue)-\(Int(size.rounded()))"
        lock.lock()
        if let cached = cache[pxKey] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let img: NSImage
        if style == .chibi, let chibi = loadChibiFrame0(provider: provider, pack: pack, size: size) {
            img = chibi
        } else {
            switch provider {
            case .codex:
                img = drawCodexLogo(size: size)
            case .ag:
                img = drawAgLogo(size: size)
            }
        }

        lock.lock()
        cache[pxKey] = img
        lock.unlock()
        return img
    }

    func availableChibiPacks() -> [ChibiPack] {
        let fm = FileManager.default
        return ChibiPack.allCases.filter { pack in
            guard let cxURL = chibiAssetURL(provider: .codex, pack: pack),
                  let agURL = chibiAssetURL(provider: .ag, pack: pack)
            else {
                return false
            }
            return fm.isReadableFile(atPath: cxURL.path) && fm.isReadableFile(atPath: agURL.path)
        }
    }

    func chibiAssetURL(provider: ProviderId, pack: ChibiPack) -> URL? {
        let fileName: String
        switch provider {
        case .codex: fileName = "openai.png"
        case .ag: fileName = "gemini.png"
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".t3/projects/t3-theme/assets/processed")
            .appendingPathComponent(pack.folderName)
            .appendingPathComponent(fileName)
    }

    func loadChibiFrame0(provider: ProviderId, pack: ChibiPack, size: CGFloat) -> NSImage? {
        guard let url = chibiAssetURL(provider: provider, pack: pack),
              let data = try? Data(contentsOf: url),
              let rep = NSBitmapImageRep(data: data),
              let fullCG = rep.cgImage
        else {
            return nil
        }
        let frameSize = min(192, fullCG.height, fullCG.width)
        guard frameSize > 0 else { return nil }
        let cropRect = CGRect(x: 0, y: 0, width: frameSize, height: frameSize)
        guard let cropped = fullCG.cropping(to: cropRect) else { return nil }

        let targetSize = NSSize(width: size, height: size)
        let image = NSImage(size: targetSize)
        image.lockFocus()
        if let ctx = NSGraphicsContext.current {
            ctx.imageInterpolation = .high
        }
        let dest = NSRect(origin: .zero, size: targetSize)
        NSGraphicsContext.current?.cgContext.draw(cropped, in: dest)
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    private func drawCodexLogo(size: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let cx = rect.midX
            let cy = rect.midY
            let r = min(rect.width, rect.height) * 0.25
            let orbit = min(rect.width, rect.height) * 0.19
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(max(1.2, size * 0.085))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            for i in 0..<6 {
                let angle = CGFloat(i) * (.pi / 3.0) + (.pi / 6.0)
                let px = cx + cos(angle) * orbit
                let py = cy + sin(angle) * orbit
                let loopRect = CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)
                let path = CGMutablePath()
                path.addArc(
                    center: CGPoint(x: loopRect.midX, y: loopRect.midY),
                    radius: r,
                    startAngle: angle - 1.25,
                    endAngle: angle + 1.55,
                    clockwise: false
                )
                ctx.addPath(path)
                ctx.strokePath()
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    private func drawAgLogo(size: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let w = rect.width
            let h = rect.height
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setLineWidth(max(1.3, size * 0.1))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            // Orbital Antigravity chevron / delta-A mark.
            let chevron = CGMutablePath()
            chevron.move(to: CGPoint(x: w * 0.20, y: h * 0.18))
            chevron.addQuadCurve(
                to: CGPoint(x: w * 0.50, y: h * 0.86),
                control: CGPoint(x: w * 0.34, y: h * 0.62)
            )
            chevron.addQuadCurve(
                to: CGPoint(x: w * 0.80, y: h * 0.18),
                control: CGPoint(x: w * 0.66, y: h * 0.62)
            )
            ctx.addPath(chevron)
            ctx.strokePath()

            let bridge = CGMutablePath()
            bridge.move(to: CGPoint(x: w * 0.31, y: h * 0.40))
            bridge.addQuadCurve(
                to: CGPoint(x: w * 0.69, y: h * 0.40),
                control: CGPoint(x: w * 0.50, y: h * 0.53)
            )
            ctx.addPath(bridge)
            ctx.strokePath()
            return true
        }
        img.isTemplate = true
        return img
    }
}
