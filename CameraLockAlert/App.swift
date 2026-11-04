import SwiftUI
import UIKit
import UserNotifications
import BackgroundTasks

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static let refreshID = "com.mkim.CameraLockAlert.recheck"

    static func scheduleRefresh() {
        let r = BGAppRefreshTaskRequest(identifier: refreshID)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // 지역 이벤트로 백그라운드 재실행될 때도 여기서 매니저가 생성되어 델리게이트가 이벤트를 받음
        _ = LocationMonitor.shared
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshID, using: nil) { task in
            AppDelegate.scheduleRefresh()
            LocationMonitor.shared.checkDelivered()
            LocationMonitor.shared.backgroundRecheck("백그라운드 재확인")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { task.setTaskCompleted(success: true) }
        }
        Self.scheduleRefresh()
        CameraAlert.shared.prepare()
        Task { @MainActor in PhoneSession.shared.activate() }
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        return true
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let t = notification.request.content.title
        LocationMonitor.shared.note("알림 표시됨(앱 켜짐): \(t)")
        return [.banner, .sound, .list]
    }
}

@main
struct CameraLockAlertApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup { ContentView().environmentObject(LocationMonitor.shared).environmentObject(CameraAlert.shared)
                .onOpenURL { url in
                    // URL(alert) 열기 → 경고 중이면 빨간 화면 다시 표시
                    if url.host == "alert", CameraAlert.shared.warning { CameraAlert.shared.start() }
                }
        }
            .onChange(of: phase) { _, p in
                if p == .active { LocationMonitor.shared.checkDelivered(); LocationMonitor.shared.backgroundRecheck("앱 열 때 재확인") }
                if p == .background { AppDelegate.scheduleRefresh() }
            }
    }
}
