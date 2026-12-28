import SwiftUI

// MARK: - Now Playing Artwork + App Icon Badge

struct NowPlayingArtworkView: View {
    let np: NowPlayingInfo
    @ObservedObject var iconLoader: AppIconLoader
    var size: CGFloat = 42

    var body: some View {
        let cornerRadius = max(8, round(size * 0.21))
        let badgeSize = max(16, round(size * 0.38))
        let mediaArtwork: PlatformImage? = {
            guard let b64 = np.artworkBase64,
                  let data = Data(base64Encoded: b64) else { return nil }
            return PlatformImage(data: data)
        }()
        let appIcon: PlatformImage? = np.appId.flatMap { iconLoader.icons[$0] }

        ZStack(alignment: .bottomTrailing) {
            if let mediaArtwork {
                Image(platformImage: mediaArtwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

                if let appIcon {
                    Image(platformImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: badgeSize, height: badgeSize)
                        .clipShape(RoundedRectangle(cornerRadius: max(4, round(badgeSize * 0.25)), style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: max(4, round(badgeSize * 0.25)), style: .continuous)
                                .stroke(Color(red: 0.09, green: 0.09, blue: 0.11), lineWidth: 1.5)
                        )
                        .offset(x: 3, y: 3)
                }
            } else if let appIcon {
                let isWide = appIcon.size.width > appIcon.size.height * 1.15
                if isWide {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: size, height: size)
                        .overlay(
                            Image(platformImage: appIcon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .padding(3)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                } else {
                    Image(platformImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                }
            } else if let appId = np.appId, !appId.isEmpty {
                AppBrandTileView(
                    appId: appId,
                    appName: np.appName ?? appId,
                    size: size,
                    cornerRadius: cornerRadius
                )
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: size, height: size)
                    .overlay(
                        Image(systemName: "tv")
                            .font(.system(size: round(size * 0.42)))
                            .foregroundColor(.secondary)
                    )
            }
        }
        .frame(width: size, height: size)
        .task(id: np.appId) {
            if let appId = np.appId, !appId.isEmpty {
                iconLoader.loadIcons(for: [TVApp(id: appId, name: np.appName ?? appId)])
            }
        }
    }
}
