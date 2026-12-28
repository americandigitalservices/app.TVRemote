import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Fetches & caches TV app icons from direct local-LAN TV endpoints (Roku/LG/Fire TV/Sony),
/// local macOS system app icons, rendered built-in Apple TV icons, and Apple's public iTunes
/// Lookup API (for TVs like Apple TV & Samsung that don't serve icons over LAN), with styled
/// offline brand tiles as fallback.
@MainActor
final class AppIconLoader: ObservableObject {
    @Published private(set) var icons: [String: PlatformImage] = [:]
    private var pending = Set<String>()
    private let cacheDir: URL

    /// Maps Apple built-in tvOS bundle IDs to their public iOS/tvOS App Store bundle IDs
    /// so we can fetch official full-bleed Apple icons via iTunes Lookup.
    static let appleStoreBundleIDs: [String: String] = [
        "com.apple.TVWatchList": "com.apple.tv",
        "com.apple.TVMusic": "com.apple.Music",
        "com.apple.podcasts": "com.apple.podcasts",
        "com.apple.Fitness": "com.apple.Fitness",
        "com.apple.facetime": "com.apple.facetime",
        "com.apple.TVPhotos": "com.apple.mobileslideshow",
        "com.apple.Arcade": "com.apple.games",
        "com.apple.TVMovies": "com.apple.MobileStore",
        "com.apple.TVShows": "com.apple.tv",
        "com.apple.Home": "com.apple.Home",
    ]

    /// Local macOS system app bundles providing real Apple icons (100% local, zero network).
    private static let macSystemAppPaths: [String: String] = [
        "com.apple.TVAppStore": "/System/Applications/App Store.app",
        "com.apple.TVSettings": "/System/Applications/System Settings.app",
        "com.apple.TVSearch": "/System/Library/CoreServices/Spotlight.app",
        "com.apple.TVWatchList": "/System/Applications/TV.app",
        "com.apple.TVMusic": "/System/Applications/Music.app",
        "com.apple.TVPhotos": "/System/Applications/Photos.app",
        "com.apple.podcasts": "/System/Applications/Podcasts.app",
        "com.apple.facetime": "/System/Applications/FaceTime.app",
        "com.apple.Arcade": "/System/Applications/Games.app",
        "com.apple.Home": "/System/Applications/Home.app",
    ]

    /// Last-resort SF Symbol fallbacks if both App Store lookup and local macOS icons fail.
    static let builtInSymbols: [String: String] = [
        "com.apple.TVAppStore": "bag.fill",
        "com.apple.Arcade": "gamecontroller.fill",
        "com.apple.TVHomeSharing": "rectangle.inset.filled.on.rectangle",
        "com.apple.TVMovies": "film.fill",
        "com.apple.TVMusic": "music.note",
        "com.apple.TVPhotos": "photo.fill",
        "com.apple.TVSearch": "magnifyingglass",
        "com.apple.TVSettings": "gearshape.fill",
        "com.apple.TVWatchList": "tv.fill",
        "com.apple.TVShows": "tv",
        "com.apple.Sing": "music.mic",
        "com.apple.facetime": "video.fill",
        "com.apple.Fitness": "figure.run",
        "com.apple.podcasts": "antenna.radiowaves.left.and.right",
    ]

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheDir = caches.appendingPathComponent("DansTVRemote/AppIcons-v5", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        // Purge legacy caches from earlier versions
        for oldName in ["DansTVRemote/AppIcons-v2", "DansTVRemote/AppIcons-v3", "DansTVRemote/AppIcons-v4"] {
            let legacy = caches.appendingPathComponent(oldName, isDirectory: true)
            if FileManager.default.fileExists(atPath: legacy.path) {
                Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: legacy)
                }
            }
        }
    }

    /// Returns true strictly for private RFC1918, link-local, or `.local` mDNS LAN URLs.
    nonisolated static func isLocalNetworkURL(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              var host = url.host?.lowercased() else {
            return false
        }
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".")
        guard parts.count == 4,
              let a = Int(parts[0]), (0...255).contains(a),
              let b = Int(parts[1]), (0...255).contains(b),
              let c = Int(parts[2]), (0...255).contains(c),
              let d = Int(parts[3]), (0...255).contains(d) else {
            return false
        }
        return a == 10 ||
            (a == 192 && b == 168) ||
            (a == 172 && (16...31).contains(b)) ||
            (a == 169 && b == 254)
    }

    func loadIcons(for apps: [TVApp]) {
        for app in apps {
            guard icons[app.id] == nil, !pending.contains(app.id) else { continue }
            pending.insert(app.id)

            let diskURL = cacheURL(for: app.id)
            #if os(macOS)
            let localPath = Self.macSystemAppPaths[app.id]
            #endif
            let mappedStoreId = Self.appleStoreBundleIDs[app.id]
            let directIconURL = app.iconURL
            let appId = app.id
            let appName = app.name

            Task { [weak self] in
                defer { self?.pending.remove(appId) }

                // 1. Check disk cache off the main thread
                let cachedData: Data? = await Task.detached(priority: .userInitiated) {
                    try? Data(contentsOf: diskURL)
                }.value
                if let cachedData, let img = PlatformImage(data: cachedData) {
                    self?.icons[appId] = img
                    return
                }

                // 1b. Direct TV-provided local-LAN icon URL only (e.g. Roku /query/icon/<id>, LG/Fire TV/Sony)
                if Self.isLocalNetworkURL(directIconURL),
                   let directIconURL,
                   let url = URL(string: directIconURL) {
                    if let (data, resp) = try? await URLSession.shared.data(from: url),
                       let http = resp as? HTTPURLResponse, http.statusCode == 200,
                       let img = PlatformImage(data: data) {
                        Task.detached(priority: .utility) {
                            try? data.write(to: diskURL, options: [.atomic])
                        }
                        self?.icons[appId] = img
                        return
                    }
                }

                // 2. Built-in tvOS apps that have no macOS equivalent (Computers, Sing):
                //    render crisp authentic Apple TV icons cross-platform on both macOS and iOS.
                if appId == "com.apple.TVHomeSharing" || appId == "com.apple.Sing" {
                    let renderedData: Data? = await Task.detached(priority: .userInitiated) {
                        guard let png = Self.renderBuiltInIconPNG(for: appId) else { return nil }
                        try? png.write(to: diskURL, options: [.atomic])
                        return png
                    }.value
                    if let renderedData, let img = PlatformImage(data: renderedData) {
                        self?.icons[appId] = img
                        return
                    }
                }

                #if os(macOS)
                // 3. Local macOS system app icon (pixel-trimmed off main thread and cached locally)
                if let localPath, FileManager.default.fileExists(atPath: localPath) {
                    let shouldCacheLocal = (mappedStoreId == nil)
                    let trimmedData: Data? = await Task.detached(priority: .userInitiated) {
                        guard let img = Self.loadTrimmedSystemAppIcon(atPath: localPath),
                              let png = Self.pngData(for: img) else { return nil }
                        if shouldCacheLocal {
                            try? png.write(to: diskURL, options: [.atomic])
                        }
                        return png
                    }.value
                    if let trimmedData, let img = PlatformImage(data: trimmedData) {
                        self?.icons[appId] = img
                        if shouldCacheLocal { return }
                    }
                }
                #else
                // 3. On iOS, render authentic tvOS icons for built-in system apps (100% offline).
                if appId == "com.apple.TVAppStore" || appId == "com.apple.TVSettings" || appId == "com.apple.TVSearch" {
                    let renderedData: Data? = await Task.detached(priority: .userInitiated) {
                        guard let png = Self.renderBuiltInIconPNG(for: appId) else { return nil }
                        try? png.write(to: diskURL, options: [.atomic])
                        return png
                    }.value
                    if let renderedData, let img = PlatformImage(data: renderedData) {
                        self?.icons[appId] = img
                        return
                    }
                }
                #endif

                // 4. Fetch official 512x512 square artwork from Apple's public iTunes Lookup API
                //    (for TVs like Apple TV & Samsung whose local protocols don't serve app icons).
                let lookupBundleId = mappedStoreId ?? appId
                let allowNameSearch = mappedStoreId == nil && !appId.hasPrefix("com.apple.")
                if let data = await Self.fetchIconData(
                    bundleID: lookupBundleId,
                    name: allowNameSearch ? appName : nil
                ),
                   let img = PlatformImage(data: data) {
                    await Task.detached(priority: .utility) {
                        try? data.write(to: diskURL, options: [.atomic])
                    }.value
                    self?.icons[appId] = img
                }
            }
        }
    }

    private func cacheURL(for bundleID: String) -> URL {
        let safe = bundleID.replacingOccurrences(of: "/", with: "_")
        return cacheDir.appendingPathComponent("\(safe).png")
    }

    #if os(macOS)
    nonisolated private static func pngData(for image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// Loads a macOS .app icon and crops away its transparent outer squircle margin
    /// so it fills the square tile cleanly edge-to-edge.
    nonisolated private static func loadTrimmedSystemAppIcon(atPath path: String) -> NSImage? {
        let icon = NSWorkspace.shared.icon(forFile: path)
        var rect = NSRect(x: 0, y: 0, width: 256, height: 256)
        guard let cg = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return icon
        }

        let w = cg.width
        let h = cg.height
        guard w > 32, h > 32,
              let ctx = CGContext(
                  data: nil,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: w * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return icon
        }

        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let raw = ctx.data else { return icon }
        let ptr = raw.assumingMemoryBound(to: UInt8.self)

        var minX = w
        var maxX = 0
        var minY = h
        var maxY = 0
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                if ptr[(row + x) * 4 + 3] > 200 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard maxX > minX + 16, maxY > minY + 16 else { return icon }
        let insetX = max(2, (maxX - minX) / 50)
        let insetY = max(2, (maxY - minY) / 50)
        let cropRect = CGRect(
            x: minX + insetX,
            y: minY + insetY,
            width: max(1, (maxX - minX) - insetX * 2),
            height: max(1, (maxY - minY) - insetY * 2)
        )
        guard let cropped = cg.cropping(to: cropRect) else { return icon }
        return NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
    }
    #endif

    // MARK: - Cross-Platform Built-In tvOS Icon Renderer

    /// Renders authentic full-bleed 256×256 PNG icons for built-in Apple TV apps that are not
    /// listed on the public App Store (Computers/Home Sharing, Search, App Store, Settings, Sing).
    nonisolated static func renderBuiltInIconPNG(for bundleId: String) -> Data? {
        let size: CGFloat = 256
        #if os(macOS)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size),
            pixelsHigh: Int(size),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ),
        let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = nsCtx
        defer { NSGraphicsContext.current = prev }
        let cg = nsCtx.cgContext
        // Flip into top-left coordinates to match UIKit's UIGraphicsImageRenderer
        cg.translateBy(x: 0, y: size)
        cg.scaleBy(x: 1, y: -1)
        guard drawBuiltInIcon(bundleId: bundleId, in: cg, size: size) else { return nil }
        return rep.representation(using: .png, properties: [:])
        #else
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
        var drawn = false
        let png = renderer.pngData { rendererCtx in
            drawn = drawBuiltInIcon(bundleId: bundleId, in: rendererCtx.cgContext, size: size)
        }
        return drawn ? png : nil
        #endif
    }

    nonisolated private static func drawBuiltInIcon(bundleId: String, in ctx: CGContext, size: CGFloat) -> Bool {
        switch bundleId {
        case "com.apple.TVHomeSharing":
            // Apple TV Computers (Home Sharing): warm orange gradient + white house with orange music note inside
            drawVerticalGradient(
                in: ctx, size: size,
                top: (1.00, 0.59, 0.14),
                bottom: (0.91, 0.30, 0.10)
            )
            drawSymbol(
                "house.fill",
                pointSize: 122,
                weight: .semibold,
                rgba: (1, 1, 1, 1),
                center: CGPoint(x: size * 0.5, y: size * 0.49),
                in: ctx
            )
            drawSymbol(
                "music.note",
                pointSize: 54,
                weight: .bold,
                rgba: (0.93, 0.36, 0.11, 1),
                center: CGPoint(x: size * 0.49, y: size * 0.57),
                in: ctx
            )
            return true

        case "com.apple.TVSearch":
            // Apple TV Search: vibrant Apple blue gradient + crisp white magnifying glass
            drawVerticalGradient(
                in: ctx, size: size,
                top: (0.13, 0.71, 1.00),
                bottom: (0.02, 0.42, 0.96)
            )
            // Subtle glass lens sheen behind the loupe
            ctx.saveGState()
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14))
            ctx.fillEllipse(in: CGRect(x: size * 0.24, y: size * 0.23, width: size * 0.37, height: size * 0.37))
            ctx.restoreGState()
            drawSymbol(
                "magnifyingglass",
                pointSize: 118,
                weight: .semibold,
                rgba: (1, 1, 1, 1),
                center: CGPoint(x: size * 0.5, y: size * 0.5),
                in: ctx
            )
            return true

        case "com.apple.TVAppStore":
            // Apple App Store: vibrant blue gradient + white geometric "A" formed by 3 overlapping rounded strokes
            drawVerticalGradient(
                in: ctx, size: size,
                top: (0.14, 0.72, 1.00),
                bottom: (0.05, 0.43, 0.98)
            )
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineWidth(size * 0.086)
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.96))

            // Left diagonal leg (top-center to bottom-left)
            ctx.move(to: CGPoint(x: size * 0.535, y: size * 0.215))
            ctx.addLine(to: CGPoint(x: size * 0.255, y: size * 0.725))
            ctx.strokePath()

            // Right diagonal leg (top-center to bottom-right)
            ctx.move(to: CGPoint(x: size * 0.465, y: size * 0.215))
            ctx.addLine(to: CGPoint(x: size * 0.745, y: size * 0.725))
            ctx.strokePath()

            // Horizontal crossbar
            ctx.move(to: CGPoint(x: size * 0.195, y: size * 0.625))
            ctx.addLine(to: CGPoint(x: size * 0.805, y: size * 0.625))
            ctx.strokePath()
            ctx.restoreGState()
            return true

        case "com.apple.TVSettings":
            // Apple TV Settings: brushed metallic gray gradient + crisp precision gear emblem
            drawVerticalGradient(
                in: ctx, size: size,
                top: (0.64, 0.66, 0.71),
                bottom: (0.38, 0.40, 0.45)
            )
            drawSymbol(
                "gearshape.fill",
                pointSize: 138,
                weight: .regular,
                rgba: (0.94, 0.95, 0.97, 0.96),
                center: CGPoint(x: size * 0.5, y: size * 0.5),
                in: ctx
            )
            ctx.saveGState()
            ctx.setStrokeColor(CGColor(srgbRed: 0.38, green: 0.40, blue: 0.45, alpha: 0.85))
            ctx.setLineWidth(size * 0.042)
            ctx.strokeEllipse(in: CGRect(x: size * 0.37, y: size * 0.37, width: size * 0.26, height: size * 0.26))
            ctx.restoreGState()
            return true

        case "com.apple.Sing":
            // Apple Music Sing: Apple Music pink-red gradient + white microphone
            drawVerticalGradient(
                in: ctx, size: size,
                top: (0.98, 0.34, 0.45),
                bottom: (0.88, 0.13, 0.33)
            )
            drawSymbol(
                "music.mic",
                pointSize: 112,
                weight: .semibold,
                rgba: (1, 1, 1, 1),
                center: CGPoint(x: size * 0.5, y: size * 0.5),
                in: ctx
            )
            return true

        default:
            return false
        }
    }

    nonisolated private static func drawVerticalGradient(
        in ctx: CGContext,
        size: CGFloat,
        top: (CGFloat, CGFloat, CGFloat),
        bottom: (CGFloat, CGFloat, CGFloat)
    ) {
        let cs = CGColorSpaceCreateDeviceRGB()
        let colors = [
            CGColor(colorSpace: cs, components: [top.0, top.1, top.2, 1.0])!,
            CGColor(colorSpace: cs, components: [bottom.0, bottom.1, bottom.2, 1.0])!,
        ] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: size / 2, y: 0),
                end: CGPoint(x: size / 2, y: size),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
    }

    nonisolated private static func drawSymbol(
        _ name: String,
        pointSize: CGFloat,
        weight: SymbolWeight,
        rgba: (CGFloat, CGFloat, CGFloat, CGFloat),
        center: CGPoint,
        in ctx: CGContext
    ) {
        #if os(macOS)
        let nsWeight: NSFont.Weight = {
            switch weight {
            case .regular: return .regular
            case .semibold: return .semibold
            case .bold: return .bold
            }
        }()
        let color = NSColor(srgbRed: rgba.0, green: rgba.1, blue: rgba.2, alpha: rgba.3)
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: nsWeight)
            .applying(.init(paletteColors: [color]))
        guard let sym = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let symSize = sym.size
        var rect = NSRect(origin: .zero, size: symSize)
        guard let symCG = sym.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return }
        // Because ctx is flipped (top-left origin), unflip locally before cgContext.draw(cgImage:)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(symCG, in: CGRect(x: -symSize.width / 2, y: -symSize.height / 2, width: symSize.width, height: symSize.height))
        ctx.restoreGState()
        #else
        let uiWeight: UIImage.SymbolWeight = {
            switch weight {
            case .regular: return .regular
            case .semibold: return .semibold
            case .bold: return .bold
            }
        }()
        let color = UIColor(red: rgba.0, green: rgba.1, blue: rgba.2, alpha: rgba.3)
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: uiWeight)
        guard let sym = UIImage(systemName: name, withConfiguration: config)?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
        let symSize = sym.size
        let drawRect = CGRect(
            x: center.x - symSize.width / 2,
            y: center.y - symSize.height / 2,
            width: symSize.width,
            height: symSize.height
        )
        UIGraphicsPushContext(ctx)
        sym.draw(in: drawRect)
        UIGraphicsPopContext()
        #endif
    }

    private enum SymbolWeight {
        case regular
        case semibold
        case bold
    }

    nonisolated private static func fetchIconData(bundleID: String, name: String?) async -> Data? {
        let country = Locale.current.region?.identifier.lowercased() ?? "us"
        var lookupURLs: [URL] = [
            URL(string: "https://itunes.apple.com/lookup?bundleId=\(bundleID)&entity=software&country=\(country)&limit=1"),
            URL(string: "https://itunes.apple.com/lookup?bundleId=\(bundleID)&entity=tvSoftware&country=\(country)&limit=1"),
        ].compactMap { $0 }

        if let name,
           let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let searchURL = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=software&country=\(country)&limit=1") {
            lookupURLs.append(searchURL)
        }

        for url in lookupURLs {
            if let (data, _) = try? await URLSession.shared.data(from: url),
               let iconURL = parseIconURL(from: data),
               let (imgData, _) = try? await URLSession.shared.data(from: iconURL),
               !imgData.isEmpty {
                return imgData
            }
        }
        return nil
    }

    nonisolated static func parseIconURL(from data: Data) -> URL? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let first = results.first,
              let urlStr = (first["artworkUrl512"] as? String) ?? (first["artworkUrl100"] as? String) else {
            return nil
        }
        return URL(string: urlStr)
    }
}
