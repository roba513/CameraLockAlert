import SwiftUI

@main
struct CameraLockAlertWatchApp: App {
    @StateObject private var session = WatchSession.shared
    var body: some Scene {
        WindowGroup { WatchContentView().environmentObject(session) }
            .backgroundTask(.watchConnectivity) {
                await WatchSession.shared.waitForConnectivityFlush()
            }
    }
}
