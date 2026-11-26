import Foundation
import AppKit

/// Fetches & caches tvOS app icons from the public iTunes Lookup API,
/// with SF Symbol fallbacks for Apple built-in tvOS apps.
@MainActor
final class AppIconLoader: ObservableObject {
    @Published private(set) var icons: [String: NSImage] = [:]
    private var pending = Set<String>()
    private let cacheDir: URL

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
        self.cacheDir = caches.appendingPathComponent("AppleTVRemote/AppIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    func loadIcons(for apps: [TVApp]) {
        for app in apps {
            guard icons[app.id] == nil,
                  !pending.contains(app.id),
                  Self.builtInSymbols[app.id] == nil else { continue }

            // Check disk cache first
            let diskURL = cacheURL(for: app.id)
            if let data = try? Data(contentsOf: diskURL), let img = NSImage(data: data) {
                icons[app.id] = img
                continue
            }

            pending.insert(app.id)
            Task {
                defer { pending.remove(app.id) }
                if let data = await Self.fetchIconData(bundleID: app.id, name: app.name),
                   let img = NSImage(data: data) {
                    try? data.write(to: diskURL)
                    icons[app.id] = img
                }
            }
        }
    }

    private func cacheURL(for bundleID: String) -> URL {
        let safe = bundleID.replacingOccurrences(of: "/", with: "_")
        return cacheDir.appendingPathComponent("\(safe).png")
    }

    private static func fetchIconData(bundleID: String, name: String) async -> Data? {
        let country = Locale.current.region?.identifier.lowercased() ?? "us"
        let lookupURLs: [URL] = [
            URL(string: "https://itunes.apple.com/lookup?bundleId=\(bundleID)&entity=tvSoftware&country=\(country)&limit=1"),
            URL(string: "https://itunes.apple.com/lookup?bundleId=\(bundleID)&entity=software&country=\(country)&limit=1"),
            name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap {
                URL(string: "https://itunes.apple.com/search?term=\($0)&entity=software&country=\(country)&limit=1")
            },
        ].compactMap { $0 }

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

    private static func parseIconURL(from data: Data) -> URL? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let first = results.first,
              let urlStr = (first["artworkUrl512"] as? String) ?? (first["artworkUrl100"] as? String) else {
            return nil
        }
        return URL(string: urlStr)
    }
}
