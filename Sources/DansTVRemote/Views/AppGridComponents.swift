import SwiftUI
import UniformTypeIdentifiers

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
                    } else if let symbol = AppIconLoader.builtInSymbols[app.id] {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.12))
                            .frame(width: 46, height: 46)
                            .overlay(
                                Image(systemName: symbol)
                                    .font(.system(size: 18))
                                    .foregroundColor(.white.opacity(0.9))
                            )
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.10))
                            .frame(width: 46, height: 46)
                            .overlay(
                                Text(String(app.name.prefix(2)).uppercased())
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.white.opacity(0.75))
                            )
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

#if os(macOS)
struct KeyboardShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let rows: [(key: String, action: String)] = [
        ("↑ ↓ ← →", "Navigate (hold to scroll)"),
        ("Return", "Select"),
        ("Esc / ⌫", "Back (hold for Home)"),
        ("H", "TV / Home (hold = Control Center)"),
        ("Space", "Play / Pause"),
        ("[  /  ]", "Skip Back / Forward 10s"),
        ("+  /  −", "Volume Up / Down"),
        ("M", "Mute (HDMI-CEC)"),
        ("K", "Toggle Live Keyboard"),
        ("⌥⌘T", "Toggle Floating Remote (Global)"),
        ("2-Finger Scroll", "Touchpad swipe over clickpad"),
        ("Mac Media Keys", "Volume, Mute, Play, Skip (focused)"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Keyboard & Trackpad Shortcuts", systemImage: "keyboard")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .controlSize(.small)
            }

            Divider()

            VStack(spacing: 6) {
                ForEach(rows, id: \.key) { row in
                    HStack {
                        Text(row.action)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.85))
                        Spacer()
                        Text(row.key)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 310)
        .background(Color(red: 0.11, green: 0.11, blue: 0.13))
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
    }
}
#endif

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
