import SwiftUI
import WidgetKit

struct RemoteComplicationEntry: TimelineEntry {
    let date: Date
}

struct RemoteComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> RemoteComplicationEntry {
        RemoteComplicationEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (RemoteComplicationEntry) -> Void) {
        completion(RemoteComplicationEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RemoteComplicationEntry>) -> Void) {
        completion(Timeline(entries: [RemoteComplicationEntry(date: .now)], policy: .never))
    }
}

struct RemoteComplicationView: View {
    @Environment(\.widgetFamily) private var family

    private let accentCyan = Color(red: 0.22, green: 0.74, blue: 0.97)

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "appletvremote.gen4.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(accentCyan)
            }
            .containerBackground(.clear, for: .widget)

        case .accessoryCorner:
            Image(systemName: "appletvremote.gen4.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(accentCyan)
                .widgetLabel {
                    Text("TV Remote")
                }
                .containerBackground(.clear, for: .widget)

        case .accessoryInline:
            Label("Dan's TV Remote", systemImage: "appletvremote.gen4.fill")
                .containerBackground(.clear, for: .widget)

        case .accessoryRectangular:
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(accentCyan.opacity(0.22))
                        .frame(width: 34, height: 34)
                    Image(systemName: "appletvremote.gen4.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(accentCyan)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Dan's TV Remote")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text("Tap to Control TV")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .containerBackground(.clear, for: .widget)

        default:
            Image(systemName: "appletvremote.gen4.fill")
                .foregroundStyle(accentCyan)
                .containerBackground(.clear, for: .widget)
        }
    }
}

struct WatchRemoteComplicationWidget: Widget {
    let kind: String = "com.americandigitalservices.DansTVRemote.watch.complication"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: RemoteComplicationProvider()) { _ in
            RemoteComplicationView()
        }
        .configurationDisplayName("Dan's TV Remote")
        .description("1-tap launch to control your TVs and audio receivers.")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryCorner,
            .accessoryInline,
            .accessoryRectangular,
        ])
    }
}

@main
struct DansTVRemoteWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        WatchRemoteComplicationWidget()
    }
}
