import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Fetches & caches TV app icons from direct TV endpoints (Roku/LG/Sony), the public iTunes Lookup API,
/// and (on macOS) local system app icons for Apple's built-in tvOS apps, with SF Symbol fallbacks.
@MainActor
final class AppIconLoader: ObservableObject {
    @Published private(set) var icons: [String: PlatformImage] = [:]
    private var pending = Set<String>()
    private let cacheDir: URL

    /// Maps Apple built-in tvOS bundle IDs to their public iOS/tvOS App Store bundle IDs
    /// so we can fetch official full-bleed Apple icons via iTunes Lookup.
    private static let appleStoreBundleIDs: [String: String] = [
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

    /// Local macOS system app bundles providing real Apple icons (used directly for apps not
    /// listed on the App Store like App Store / Settings / Search, and as local fallbacks).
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
        self.cacheDir = caches.appendingPathComponent("DansTVRemote/AppIcons-v2", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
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

                // 1b. Direct TV-provided icon URL (e.g. Roku /query/icon/<id>, LG/Sony icons)
                if let directIconURL, let url = URL(string: directIconURL) {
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

                #if os(macOS)
                // 2. Special built-in tvOS icons rendered & cached to disk
                if appId == "com.apple.TVHomeSharing" || appId == "com.apple.Sing" {
                    let renderedData: Data? = await Task.detached(priority: .userInitiated) {
                        let img = appId == "com.apple.TVHomeSharing"
                            ? Self.renderComputersIcon()
                            : Self.renderSingIcon()
                        guard let img, let png = Self.pngData(for: img) else { return nil }
                        try? png.write(to: diskURL, options: [.atomic])
                        return png
                    }.value
                    if let renderedData, let img = PlatformImage(data: renderedData) {
                        self?.icons[appId] = img
                        return
                    }
                }

                // 3. Local macOS system app icon (pixel-trimmed off main thread and cached if no App Store mapping)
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
                #endif

                // 4. Fetch official 512x512 square artwork from iTunes Lookup API
                let lookupBundleId = mappedStoreId ?? appId
                if let data = await Self.fetchIconData(
                    bundleID: lookupBundleId,
                    name: mappedStoreId != nil ? nil : appName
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

    /// Renders macOS's real Mac computer icon centered on a square tile for Computers (Home Sharing).
    nonisolated private static func renderComputersIcon() -> NSImage? {
        guard let computer = NSImage(named: NSImage.computerName) else { return nil }
        let size = NSSize(width: 192, height: 192)
        let out = NSImage(size: size)
        out.lockFocus()
        defer { out.unlockFocus() }

        let bg = NSGradient(
            starting: NSColor(red: 0.96, green: 0.54, blue: 0.16, alpha: 1.0),
            ending: NSColor(red: 0.88, green: 0.34, blue: 0.12, alpha: 1.0)
        )
        bg?.draw(in: NSRect(origin: .zero, size: size), angle: -90)

        let iconSize: CGFloat = 128
        let target = NSRect(
            x: (size.width - iconSize) / 2,
            y: (size.height - iconSize) / 2,
            width: iconSize,
            height: iconSize
        )
        computer.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0)
        return out
    }

    /// Renders a square Apple Music Sing-styled icon (Apple Music pink-red gradient + microphone glyph).
    nonisolated private static func renderSingIcon() -> NSImage? {
        let size = NSSize(width: 192, height: 192)
        let out = NSImage(size: size)
        out.lockFocus()
        defer { out.unlockFocus() }

        let bg = NSGradient(
            starting: NSColor(red: 0.98, green: 0.34, blue: 0.45, alpha: 1.0),
            ending: NSColor(red: 0.88, green: 0.13, blue: 0.33, alpha: 1.0)
        )
        bg?.draw(in: NSRect(origin: .zero, size: size), angle: -90)

        let config = NSImage.SymbolConfiguration(pointSize: 78, weight: .semibold)
            .applying(.init(paletteColors: [.white]))
        if let mic = NSImage(systemSymbolName: "music.mic", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let s = mic.size
            let target = NSRect(
                x: (size.width - s.width) / 2,
                y: (size.height - s.height) / 2,
                width: s.width,
                height: s.height
            )
            mic.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0)
        }
        return out
    }
    #endif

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

    nonisolated private static func parseIconURL(from data: Data) -> URL? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let first = results.first,
              let urlStr = (first["artworkUrl512"] as? String) ?? (first["artworkUrl100"] as? String) else {
            return nil
        }
        return URL(string: urlStr)
    }
}
