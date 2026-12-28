import SwiftUI
import UniformTypeIdentifiers

// MARK: - Offline Brand Tile (100% Local Fallback When TV Doesn't Serve Icons Over LAN)

struct AppBrandVisual {
    let colors: [Color]
    let label: String?
    let symbol: String?

    static func resolve(appId: String, appName: String) -> AppBrandVisual {
        let idLower = appId.lowercased()
        let nameLower = appName.lowercased()
        let key = "\(idLower) \(nameLower)"

        if idLower == "com.apple.tvsettings" {
            return AppBrandVisual(colors: [Color(hex: 0x6B7280), Color(hex: 0x374151)], label: nil, symbol: "gearshape.fill")
        }
        if idLower == "com.apple.tvappstore" {
            return AppBrandVisual(colors: [Color(hex: 0x38BDF8), Color(hex: 0x1D4ED8)], label: nil, symbol: "bag.fill")
        }
        if idLower == "com.apple.tvsearch" {
            return AppBrandVisual(colors: [Color(hex: 0x64748B), Color(hex: 0x334155)], label: nil, symbol: "magnifyingglass")
        }
        if idLower == "com.apple.tvhomesharing" {
            return AppBrandVisual(colors: [Color(hex: 0xFB923C), Color(hex: 0xEA580C)], label: nil, symbol: "desktopcomputer")
        }
        if idLower == "com.apple.sing" {
            return AppBrandVisual(colors: [Color(hex: 0xF43F5E), Color(hex: 0xBE123C)], label: nil, symbol: "music.mic")
        }
        if idLower == "com.apple.tvmusic" || nameLower.contains("apple music") {
            return AppBrandVisual(colors: [Color(hex: 0xFA2D48), Color(hex: 0xBE123C)], label: nil, symbol: "music.note")
        }
        if idLower == "com.apple.podcasts" || nameLower.contains("podcast") {
            return AppBrandVisual(colors: [Color(hex: 0xA855F7), Color(hex: 0x6D28D9)], label: nil, symbol: "antenna.radiowaves.left.and.right")
        }
        if idLower == "com.apple.tvphotos" || nameLower.contains("photos") {
            return AppBrandVisual(colors: [Color(hex: 0x38BDF8), Color(hex: 0x0284C7)], label: nil, symbol: "photo.fill")
        }
        if idLower == "com.apple.fitness" || nameLower.contains("fitness") {
            return AppBrandVisual(colors: [Color(hex: 0x84CC16), Color(hex: 0x4D7C0F)], label: nil, symbol: "figure.run")
        }
        if idLower == "com.apple.arcade" || nameLower.contains("arcade") {
            return AppBrandVisual(colors: [Color(hex: 0xEF4444), Color(hex: 0x991B1B)], label: nil, symbol: "gamecontroller.fill")
        }
        if idLower == "com.apple.facetime" || nameLower.contains("facetime") {
            return AppBrandVisual(colors: [Color(hex: 0x22C55E), Color(hex: 0x15803D)], label: nil, symbol: "video.fill")
        }
        if key.contains("netflix") {
            return AppBrandVisual(colors: [Color(hex: 0xE50914), Color(hex: 0x8B0000)], label: "N", symbol: nil)
        }
        if nameLower.contains("youtube tv") || idLower.contains("tv.youtube") {
            return AppBrandVisual(colors: [Color(hex: 0xDC2626), Color(hex: 0x7F1D1D)], label: "YTV", symbol: nil)
        }
        if key.contains("youtube") {
            return AppBrandVisual(colors: [Color(hex: 0xFF0000), Color(hex: 0xB91C1C)], label: nil, symbol: "play.fill")
        }
        if idLower.contains("tvwatchlist") || idLower.contains("tv.apple") || nameLower.contains("apple tv") {
            return AppBrandVisual(colors: [Color(hex: 0x27272A), Color(hex: 0x09090B)], label: "tv", symbol: nil)
        }
        if key.contains("disney") {
            return AppBrandVisual(colors: [Color(hex: 0x1E40AF), Color(hex: 0x0F172A)], label: "D+", symbol: nil)
        }
        if idLower.contains("primevideo") || nameLower.contains("prime video") || idLower.contains("avod") {
            return AppBrandVisual(colors: [Color(hex: 0x0284C7), Color(hex: 0x075985)], label: "prime", symbol: nil)
        }
        if key.contains("hulu") {
            return AppBrandVisual(colors: [Color(hex: 0x1CE783), Color(hex: 0x047857)], label: "hulu", symbol: nil)
        }
        if key.contains("hbo") || idLower.contains("play.max") || nameLower == "max" {
            return AppBrandVisual(colors: [Color(hex: 0x2563EB), Color(hex: 0x1E1B4B)], label: "max", symbol: nil)
        }
        if key.contains("spotify") {
            return AppBrandVisual(colors: [Color(hex: 0x1DB954), Color(hex: 0x15803D)], label: nil, symbol: "music.note")
        }
        if key.contains("plex") {
            return AppBrandVisual(colors: [Color(hex: 0xE5A00D), Color(hex: 0xB45309)], label: "plex", symbol: nil)
        }
        if key.contains("peacock") {
            return AppBrandVisual(colors: [Color(hex: 0x3F3F46), Color(hex: 0x18181B)], label: "PCK", symbol: nil)
        }
        if key.contains("paramount") || idLower.contains("cbs") {
            return AppBrandVisual(colors: [Color(hex: 0x0064FF), Color(hex: 0x1E3A8A)], label: "P+", symbol: nil)
        }
        if key.contains("twitch") {
            return AppBrandVisual(colors: [Color(hex: 0x9146FF), Color(hex: 0x5B21B6)], label: nil, symbol: "tv.fill")
        }
        if key.contains("espn") {
            return AppBrandVisual(colors: [Color(hex: 0xDC2626), Color(hex: 0x991B1B)], label: "ESPN", symbol: nil)
        }
        if key.contains("crunchyroll") {
            return AppBrandVisual(colors: [Color(hex: 0xF97316), Color(hex: 0xC2410C)], label: "CR", symbol: nil)
        }
        if key.contains("tubi") {
            return AppBrandVisual(colors: [Color(hex: 0x7C3AED), Color(hex: 0x4C1D95)], label: "tubi", symbol: nil)
        }
        if key.contains("pluto") {
            return AppBrandVisual(colors: [Color(hex: 0xEAB308), Color(hex: 0xA16207)], label: "pluto", symbol: nil)
        }
        if key.contains("roku") {
            return AppBrandVisual(colors: [Color(hex: 0x7C3AED), Color(hex: 0x4C1D95)], label: nil, symbol: "tv.fill")
        }
        if let sym = AppIconLoader.builtInSymbols[appId] {
            return AppBrandVisual(colors: [Color(hex: 0x334155), Color(hex: 0x1E293B)], label: nil, symbol: sym)
        }

        let palette: [[Color]] = [
            [Color(hex: 0x2563EB), Color(hex: 0x1E3A8A)],
            [Color(hex: 0x0D9488), Color(hex: 0x115E59)],
            [Color(hex: 0x7C3AED), Color(hex: 0x4C1D95)],
            [Color(hex: 0xEA580C), Color(hex: 0x9A3412)],
            [Color(hex: 0xDB2777), Color(hex: 0x831843)],
            [Color(hex: 0x0284C7), Color(hex: 0x0C4A6E)],
        ]
        var hash: UInt64 = 5381
        for byte in appName.utf8 {
            hash = ((hash &<< 5) &+ hash) &+ UInt64(byte)
        }
        let colors = palette[Int(hash % UInt64(palette.count))]
        let words = appName.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
        let monogram: String? = {
            if words.count >= 2, let f = words[0].first, let s = words[1].first {
                return "\(f)\(s)".uppercased()
            }
            if let first = words.first {
                return String(first.prefix(2)).uppercased()
            }
            return nil
        }()
        return AppBrandVisual(colors: colors, label: monogram, symbol: monogram == nil ? "app.fill" : nil)
    }
}

struct AppBrandTileView: View {
    let appId: String
    let appName: String
    var size: CGFloat = 46
    var cornerRadius: CGFloat = 10

    var body: some View {
        let visual = AppBrandVisual.resolve(appId: appId, appName: appName)
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: visual.colors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(width: size, height: size)
            .overlay {
                if let label = visual.label {
                    let scale: CGFloat = label.count <= 2 ? 0.40 : (label.count <= 3 ? 0.30 : 0.23)
                    Text(label)
                        .font(.system(size: max(9, round(size * scale)), weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 2)
                } else if let symbol = visual.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: max(12, round(size * 0.42)), weight: .semibold))
                        .foregroundColor(.white)
                }
            }
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0
        )
    }
}

// MARK: - App Grid Tile + Drag Reorder Delegate

struct AppTileView: View {
    let app: TVApp
    @ObservedObject var iconLoader: AppIconLoader
    let onTap: () -> Void
    var onPinToTop: (() -> Void)? = nil

    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                ZStack {
                    if let img = iconLoader.icons[app.id] {
                        let isWideBanner = img.size.width > img.size.height * 1.15
                        if isWideBanner {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                                .frame(width: 46, height: 46)
                                .overlay(
                                    Image(platformImage: img)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .padding(3)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else {
                            Image(platformImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 46, height: 46)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    } else {
                        AppBrandTileView(appId: app.id, appName: app.name, size: 46, cornerRadius: 10)
                    }
                }
                .scaleEffect(isHovered ? 1.06 : 1.0)
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .shadow(color: .black.opacity(0.35), radius: isHovered ? 4 : 2, y: 1)

                Text(app.name)
                    .font(.system(size: 9))
                    .foregroundColor(.white.opacity(isHovered ? 1.0 : 0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 56)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Launch \(app.name)") { onTap() }
            if let onPinToTop {
                Button("Move to Top") { onPinToTop() }
            }
        }
        .platformHelp("Launch \(app.name) (drag to reorder)")
    }
}

struct AppDropDelegate: DropDelegate {
    let targetAppId: String
    @Binding var draggingAppId: String?
    let onMove: (String, String) -> Void

    func dropEntered(info: DropInfo) {
        guard let from = draggingAppId, from != targetAppId else { return }
        onMove(from, targetAppId)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingAppId = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
