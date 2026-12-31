import SwiftUI

@main
struct DansTVRemoteiOSApp: App {
    @StateObject private var controller = RemoteController()

    var body: some Scene {
        WindowGroup {
            RemoteView(controller: controller)
                .preferredColorScheme(.dark)
                .onAppear {
                    WatchSessionBridge.shared.attach(to: controller)
                }
        }
    }
}
