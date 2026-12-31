import SwiftUI

@main
struct DansTVRemoteWatchApp: App {
    @StateObject private var client = WatchSessionClient()

    var body: some Scene {
        WindowGroup {
            WatchRemoteView(client: client)
        }
    }
}
