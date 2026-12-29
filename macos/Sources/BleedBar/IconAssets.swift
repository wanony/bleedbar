import AppKit
import CoreGraphics
import Foundation

// Default provider icons are original local geometric vector marks (template images).
// BleedBar is an unofficial personal tool not affiliated with or endorsed by OpenAI or Google.
// No third-party mascot/avatar images are bundled; chibi sprites and custom avatars load
// strictly from user-local files at runtime when explicitly enabled by the user.
final class IconAssets {
    static let shared = IconAssets()

    private var cache: [String: NSImage] = [:]
    private let lock = NSLock()

    private init() {}

    func defaultAvatarsDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("BleedBar/avatars", isDirectory: true)
    }

    func customAvatarURL(for provider: ProviderId, baseDir: URL? = nil) -> URL {
        let dir = baseDir ?? defaultAvatarsDirectory()
        let fileName: String
        switch provider {
        case .codex: fileName = "codex.png"
        case .ag: fileName = "ag.png"
        }
        return dir.appendingPathComponent(fileName)
    }

    func hasCustomAvatar(for provider: ProviderId, baseDir: URL? = nil) -> Bool {
        let url = customAvatarURL(for: provider, baseDir: baseDir)
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    @discardableResult
    func importCustomAvatar(from sourceURL: URL, for provider: ProviderId, baseDir: URL? = nil) -> Bool {
        guard let data = try? Data(contentsOf: sourceURL),
              let sourceImage = NSImage(data: data)
        else {
            return false
        }
        var proposed = NSRect(origin: .zero, size: sourceImage.size)
        guard let cgSource = sourceImage.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
              cgSource.width > 0, cgSource.height > 0
        else {
            return false
        }

        // Center-crop to square and resample cleanly to 64x64 RGBA PNG.
        let side = min(cgSource.width, cgSource.height)
        let originX = (cgSource.width - side) / 2
        let originY = (cgSource.height - side) / 2
        let cropRect = CGRect(x: originX, y: originY, width: side, height: side)
        guard let cropped = cgSource.cropping(to: cropRect) else { return false }

        let px = 64
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return false
        }
        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return false
        }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        ctx.cgContext.clear(CGRect(x: 0, y: 0, width: px, height: px))
        ctx.cgContext.draw(cropped, in: CGRect(x: 0, y: 0, width: px, height: px))
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            return false
        }

        let destURL = customAvatarURL(for: provider, baseDir: baseDir)
        do {
            try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try pngData.write(to: destURL, options: .atomic)
        } catch {
            return false
        }
        if baseDir == nil {
            invalidateCache(for: provider)
        }
        return true
    }

    func invalidateCache(for provider: ProviderId? = nil) {
        lock.lock()
        if let provider = provider {
            let prefix = "\(provider.rawValue)-"
            cache = cache.filter { !$0.key.hasPrefix(prefix) }
        } else {
            cache.removeAll()
        }
        lock.unlock()
    }

    func loadCustomAvatar(provider: ProviderId, size: CGFloat, baseDir: URL? = nil) -> NSImage? {
        let url = customAvatarURL(for: provider, baseDir: baseDir)
        guard let data = try? Data(contentsOf: url),
              let rep = NSBitmapImageRep(data: data),
              let cg = rep.cgImage
        else {
            return nil
        }
        return renderScaledImage(cg: cg, size: size, circularClip: true)
    }

    func icon(for provider: ProviderId, style: IconStyle, pack: ChibiPack, size: CGFloat) -> NSImage {
        let pxKey = "\(provider.rawValue)-\(style.rawValue)-\(pack.rawValue)-\(Int(size.rounded()))"
        lock.lock()
        if let cached = cache[pxKey] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let img: NSImage
        if style == .custom, let custom = loadCustomAvatar(provider: provider, size: size) {
            img = custom
        } else if style == .chibi, let chibi = loadChibiFrame0(provider: provider, pack: pack, size: size) {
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
        return renderScaledImage(cg: cropped, size: size, circularClip: false)
    }

    private func renderScaledImage(cg: CGImage, size: CGFloat, circularClip: Bool) -> NSImage {
        let targetSize = NSSize(width: size, height: size)
        let image = NSImage(size: targetSize)
        image.lockFocus()
        if let ctx = NSGraphicsContext.current {
            ctx.imageInterpolation = .high
            let dest = NSRect(origin: .zero, size: targetSize)
            if circularClip {
                let clip = NSBezierPath(ovalIn: dest)
                clip.addClip()
            }
            ctx.cgContext.draw(cg, in: dest)
        }
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    // Minimal geometric 6-arc hexagonal knot mark (original procedural artwork).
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
                let path = CGMutablePath()
                path.addArc(
                    center: CGPoint(x: px, y: py),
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

    // Minimal geometric orbital delta-A chevron mark (original procedural artwork).
    private func drawAgLogo(size: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let w = rect.width
            let h = rect.height
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(max(1.3, size * 0.1))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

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
