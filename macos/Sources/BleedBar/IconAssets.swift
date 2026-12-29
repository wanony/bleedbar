import AppKit
import CoreGraphics
import Foundation

// Icons are loaded dynamically at runtime from user-local files:
// 1. Preserved provider brand logos in ~/Library/Application Support/BleedBar/provider-logos/
//    (one-time local copy of Codex & Antigravity icons from CodexBar if present, zero ongoing dependency).
// 2. Installed official app bundle icons via NSWorkspace when preserved logos are absent.
// 3. Built-in minimal monochrome template badges when neither local source exists.
// No third-party trademarks, mascot sprites, or personal avatars are bundled in this repo or release.
// BleedBar is an unofficial tool not affiliated with or endorsed by OpenAI or Google.
final class IconAssets {
    static let shared = IconAssets()

    private var cache: [String: NSImage] = [:]
    private let lock = NSLock()
    private var didAttemptBrandImport = false
    private(set) var customAvatarRevision: UInt64 = 0
    var forceFallbackLogos: Bool = false

    private init() {}

    func defaultProviderLogosDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("BleedBar/provider-logos", isDirectory: true)
    }

    func preservedBrandLogoURL(for provider: ProviderId, baseDir: URL? = nil) -> URL {
        let dir = baseDir ?? defaultProviderLogosDirectory()
        let fileName = provider == .codex ? "Brand-ProviderIcon-codex.png" : "Brand-ProviderIcon-antigravity.png"
        return dir.appendingPathComponent(fileName)
    }

    func hasPreservedBrandLogo(for provider: ProviderId, baseDir: URL? = nil) -> Bool {
        FileManager.default.isReadableFile(atPath: preservedBrandLogoURL(for: provider, baseDir: baseDir).path)
    }

    func importPreservedBrandLogosFromCodexBarIfNeeded(destDir: URL? = nil) {
        if destDir == nil {
            lock.lock()
            let already = didAttemptBrandImport
            didAttemptBrandImport = true
            lock.unlock()
            if already { return }
        }
        let fm = FileManager.default
        let sourceDir = URL(fileURLWithPath: "/Applications/CodexBar.app/Contents/Resources/CodexBar_CodexBar.bundle/Contents/Resources")
        guard fm.fileExists(atPath: sourceDir.path) else { return }

        for provider in ProviderId.allCases {
            let dest = preservedBrandLogoURL(for: provider, baseDir: destDir)
            if fm.isReadableFile(atPath: dest.path) { continue }
            let src = sourceDir.appendingPathComponent(dest.lastPathComponent)
            guard fm.isReadableFile(atPath: src.path) else { continue }
            do {
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: src, to: dest)
            } catch {
                // Non-fatal: falls back to installed app icon or minimal template mark.
            }
        }
    }

    func loadPreservedBrandLogo(provider: ProviderId, size: CGFloat, baseDir: URL? = nil) -> NSImage? {
        let url = preservedBrandLogoURL(for: provider, baseDir: baseDir)
        guard let cg = loadCGImage(from: url) else { return nil }
        let trimmed = trimTransparentPadding(cgImage: cg, insetRatio: 0.05)
        return makeRetinaImage(cg: trimmed, pointSize: size, circularClip: false, isTemplate: false)
    }

    func defaultAvatarsDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("BleedBar/avatars", isDirectory: true)
    }

    func customAvatarURL(for provider: ProviderId, baseDir: URL? = nil) -> URL {
        let dir = baseDir ?? defaultAvatarsDirectory()
        let fileName = provider == .codex ? "codex.png" : "ag.png"
        return dir.appendingPathComponent(fileName)
    }

    func hasCustomAvatar(for provider: ProviderId, baseDir: URL? = nil) -> Bool {
        FileManager.default.isReadableFile(atPath: customAvatarURL(for: provider, baseDir: baseDir).path)
    }

    func hasInstalledAppIcon(for provider: ProviderId) -> Bool {
        resolveInstalledAppURL(for: provider) != nil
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

        let side = min(cgSource.width, cgSource.height)
        let originX = (cgSource.width - side) / 2
        let originY = (cgSource.height - side) / 2
        guard let cropped = cgSource.cropping(to: CGRect(x: originX, y: originY, width: side, height: side)),
              let rep = renderToBitmapRep(cg: cropped, pointSize: 32, scale: 2, circularClip: false),
              let pngData = rep.representation(using: .png, properties: [:])
        else {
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
            lock.lock()
            customAvatarRevision &+= 1
            lock.unlock()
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
        return makeRetinaImage(cg: cg, pointSize: size, circularClip: true, isTemplate: false)
    }

    func icon(for provider: ProviderId, style: IconStyle, pack: ChibiPack, size: CGFloat, isDark: Bool = true) -> NSImage {
        let themeTag = isDark ? "dark" : "light"
        let fbTag = forceFallbackLogos ? "fb" : "rt"
        let key = "\(provider.rawValue)-\(style.rawValue)-\(pack.rawValue)-\(Int((size * 2).rounded()))-\(themeTag)-\(fbTag)"
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let img: NSImage
        if style == .custom, let custom = loadCustomAvatar(provider: provider, size: size) {
            img = custom
        } else if style == .chibi, let chibi = loadChibiFrame0(provider: provider, pack: pack, size: size) {
            img = chibi
        } else if !forceFallbackLogos {
            importPreservedBrandLogosFromCodexBarIfNeeded()
            if let brand = loadPreservedBrandLogo(provider: provider, size: size) {
                img = brand
            } else if let official = loadInstalledOfficialIcon(provider: provider, size: size, isDark: isDark) {
                img = official
            } else {
                img = drawMinimalFallbackBadge(provider: provider, size: size)
            }
        } else {
            img = drawMinimalFallbackBadge(provider: provider, size: size)
        }

        lock.lock()
        cache[key] = img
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
        let fileName = provider == .codex ? "openai.png" : "gemini.png"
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
        guard let cropped = fullCG.cropping(to: CGRect(x: 0, y: 0, width: frameSize, height: frameSize)) else {
            return nil
        }
        return makeRetinaImage(cg: cropped, pointSize: size, circularClip: false, isTemplate: false)
    }

    // MARK: - Official Local Installed App Icon Loading

    private func resolveInstalledAppURL(for provider: ProviderId) -> URL? {
        let ws = NSWorkspace.shared
        let fm = FileManager.default
        let bundleIds: [String]
        let paths: [String]
        switch provider {
        case .codex:
            bundleIds = ["com.openai.codex", "com.openai.chat"]
            paths = ["/Applications/Codex.app", "/Applications/ChatGPT.app"]
        case .ag:
            bundleIds = ["com.google.antigravity"]
            paths = ["/Applications/Antigravity.app"]
        }
        for bid in bundleIds {
            if let url = ws.urlForApplication(withBundleIdentifier: bid), fm.fileExists(atPath: url.path) {
                return url
            }
        }
        for path in paths where fm.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private func loadInstalledOfficialIcon(provider: ProviderId, size: CGFloat, isDark: Bool) -> NSImage? {
        guard let appURL = resolveInstalledAppURL(for: provider) else { return nil }
        let resURL = appURL.appendingPathComponent("Contents/Resources")
        let fm = FileManager.default

        switch provider {
        case .codex:
            let preferredNames = isDark
                ? ["icon-codex-dark-color.png", "icon-codex-light.png"]
                : ["icon-codex-light.png", "icon-codex-dark-color.png"]
            for name in preferredNames {
                let candidate = resURL.appendingPathComponent(name)
                if fm.isReadableFile(atPath: candidate.path),
                   let cg = loadCGImage(from: candidate) {
                    let trimmed = trimTransparentPadding(cgImage: cg, insetRatio: 0.03)
                    return makeRetinaImage(cg: trimmed, pointSize: size, circularClip: false, isTemplate: false)
                }
            }
            let tpl = resURL.appendingPathComponent("chatgptTemplate@2x.png")
            if fm.isReadableFile(atPath: tpl.path),
               let cg = loadCGImage(from: tpl) {
                return makeRetinaImage(cg: cg, pointSize: size, circularClip: false, isTemplate: true)
            }
        case .ag:
            let icns = resURL.appendingPathComponent("icon.icns")
            if fm.isReadableFile(atPath: icns.path),
               let img = NSImage(contentsOf: icns),
               let cg = bestCGImage(from: img) {
                let trimmed = trimTransparentPadding(cgImage: cg, insetRatio: 0.03)
                return makeRetinaImage(cg: trimmed, pointSize: size, circularClip: false, isTemplate: false)
            }
        }

        let wsIcon = NSWorkspace.shared.icon(forFile: appURL.path)
        if let cg = bestCGImage(from: wsIcon) {
            let trimmed = trimTransparentPadding(cgImage: cg, insetRatio: 0.03)
            return makeRetinaImage(cg: trimmed, pointSize: size, circularClip: false, isTemplate: false)
        }
        return nil
    }

    private func loadCGImage(from url: URL) -> CGImage? {
        guard let data = try? Data(contentsOf: url),
              let rep = NSBitmapImageRep(data: data)
        else {
            return nil
        }
        return rep.cgImage
    }

    private func bestCGImage(from image: NSImage) -> CGImage? {
        var best: CGImage?
        var bestPixels = 0
        for rep in image.representations {
            if let bitmap = rep as? NSBitmapImageRep, let cg = bitmap.cgImage {
                let px = cg.width * cg.height
                if px > bestPixels {
                    bestPixels = px
                    best = cg
                }
            }
        }
        if let found = best { return found }
        var rect = NSRect(x: 0, y: 0, width: 256, height: 256)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    private func trimTransparentPadding(cgImage: CGImage, insetRatio: CGFloat) -> CGImage {
        let width = cgImage.width
        let height = cgImage.height
        guard width >= 16, height >= 16 else { return cgImage }

        // Scan alpha channel on a bounded <=128px proxy to keep launch fast.
        let maxScan = 128
        let scanW = min(maxScan, width)
        let scanH = min(maxScan, height)
        var alphaPixels = [UInt8](repeating: 0, count: scanW * scanH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &alphaPixels,
            width: scanW,
            height: scanH,
            bitsPerComponent: 8,
            bytesPerRow: scanW,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else {
            return cgImage
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: scanW, height: scanH))

        var minX = scanW
        var maxX = -1
        var minY = scanH
        var maxY = -1
        for y in 0..<scanH {
            let row = y * scanW
            for x in 0..<scanW where alphaPixels[row + x] > 8 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return cgImage }

        let scaleX = CGFloat(width) / CGFloat(scanW)
        let scaleY = CGFloat(height) / CGFloat(scanH)
        let contentW = CGFloat(maxX - minX + 1) * scaleX
        let contentH = CGFloat(maxY - minY + 1) * scaleY
        let side = max(contentW, contentH) * (1.0 + insetRatio * 2.0)

        let centerX = (CGFloat(minX + maxX + 1) * 0.5) * scaleX
        let centerY = (CGFloat(minY + maxY + 1) * 0.5) * scaleY
        var cropX = floor(centerX - side * 0.5)
        var cropY = floor(centerY - side * 0.5)
        let cropSide = min(ceil(side), CGFloat(min(width, height)))
        cropX = max(0, min(cropX, CGFloat(width) - cropSide))
        cropY = max(0, min(cropY, CGFloat(height) - cropSide))

        let cropRect = CGRect(x: cropX, y: cropY, width: cropSide, height: cropSide)
        return cgImage.cropping(to: cropRect) ?? cgImage
    }

    // MARK: - Retina Rendering & Minimal Monochrome Fallback

    private func renderToBitmapRep(cg: CGImage, pointSize: CGFloat, scale: CGFloat, circularClip: Bool) -> NSBitmapImageRep? {
        let px = max(1, Int((pointSize * scale).rounded()))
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
            return nil
        }
        rep.size = NSSize(width: pointSize, height: pointSize)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = nsCtx
        let cgCtx = nsCtx.cgContext
        // NSGraphicsContext(bitmapImageRep:) already maps logical `rep.size` to backing pixels.
        cgCtx.clear(CGRect(x: 0, y: 0, width: pointSize, height: pointSize))
        cgCtx.interpolationQuality = .high
        let dest = CGRect(x: 0, y: 0, width: pointSize, height: pointSize)
        if circularClip {
            let clip = NSBezierPath(ovalIn: dest)
            clip.addClip()
        }
        cgCtx.draw(cg, in: dest)
        nsCtx.flushGraphics()
        return rep
    }

    private func makeRetinaImage(cg: CGImage, pointSize: CGFloat, circularClip: Bool, isTemplate: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: pointSize, height: pointSize))
        if let rep = renderToBitmapRep(cg: cg, pointSize: pointSize, scale: 2.0, circularClip: circularClip) {
            image.addRepresentation(rep)
        } else {
            image.addRepresentation(NSBitmapImageRep(cgImage: cg))
        }
        image.isTemplate = isTemplate
        return image
    }

    private func drawMinimalFallbackBadge(provider: ProviderId, size: CGFloat) -> NSImage {
        let glyph = provider == .codex ? ">_" : "AG"
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let inset = rect.insetBy(dx: 0.75, dy: 0.75)
            let box = NSBezierPath(roundedRect: inset, xRadius: 4, yRadius: 4)
            NSColor.black.setStroke()
            box.lineWidth = 1.2
            box.stroke()

            let fontSize = max(7.0, size * 0.44)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold),
                .foregroundColor: NSColor.black,
            ]
            let textSize = glyph.size(withAttributes: attrs)
            let origin = NSPoint(
                x: (rect.width - textSize.width) * 0.5,
                y: (rect.height - textSize.height) * 0.5
            )
            glyph.draw(at: origin, withAttributes: attrs)
            return true
        }
        img.isTemplate = true
        return img
    }
}
