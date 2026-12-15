import SwiftUI

// MARK: - Now Playing Artwork + App Icon Badge

struct NowPlayingArtworkView: View {
    let np: NowPlayingInfo
    @ObservedObject var iconLoader: AppIconLoader

    var body: some View {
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
                    .frame(width: 42, height: 42)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                if let appIcon {
                    Image(platformImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(Color(red: 0.09, green: 0.09, blue: 0.11), lineWidth: 1.5)
                        )
                        .offset(x: 3, y: 3)
                }
            } else if let appIcon {
                let isWide = appIcon.size.width > appIcon.size.height * 1.15
                if isWide {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 42, height: 42)
                        .overlay(
                            Image(platformImage: appIcon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .padding(3)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                } else {
                    Image(platformImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            } else {
                let symbol = np.appId.flatMap { AppIconLoader.builtInSymbols[$0] } ?? "tv"
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 42, height: 42)
                    .overlay(
                        Image(systemName: symbol)
                            .foregroundColor(.secondary)
                    )
            }
        }
        .frame(width: 42, height: 42)
        .task(id: np.appId) {
            if let appId = np.appId, !appId.isEmpty {
                iconLoader.loadIcons(for: [TVApp(id: appId, name: np.appName ?? appId)])
            }
        }
    }
}
