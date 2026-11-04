import Foundation
import Combine
import WatchConnectivity

/// 아이폰 ↔ 워치 연결. 상태를 applicationContext로 보내고, 워치 명령(check/testAlarm/stop)을 처리한다.
@MainActor
final class PhoneSession: NSObject, WCSessionDelegate {
    static let shared = PhoneSession()
    private var bag = Set<AnyCancellable>()

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        let m = LocationMonitor.shared, a = CameraAlert.shared
        Publishers.CombineLatest4(m.$lastResult, m.$message, a.$isActive, m.$currentPlaceName)
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.push() }
            .store(in: &bag)
        if CameraAlert.shared.isActive { pingWatch("siren") }
    }

    func status() -> [String: Any] {
        let m = LocationMonitor.shared
        let region = UserDefaults.standard.string(forKey: "lastRegionState")
        var inside = "unknown"
        if m.message.contains("회사 안") || region == "satisfied" { inside = "inside" }
        if m.message.contains("회사 밖") || (region == "unsatisfied" && !m.message.contains("회사 안")) { inside = "outside" }
        var s: [String: Any] = ["location": inside, "message": m.message,
                                "siren": CameraAlert.shared.isActive, "sent": Date().timeIntervalSince1970]
        if inside == "inside", let n = m.currentPlaceName { s["place"] = n }
        if let r = m.lastResult {
            s["usable"] = r.usable
            s["lastCheck"] = r.date.timeIntervalSince1970
            s["trigger"] = r.trigger
        }
        return s
    }

    func push() {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { return }
        try? WCSession.default.updateApplicationContext(status())
    }

    /// 워치 앱이 켜져 있으면 즉시, 아니면 백그라운드 큐로 경보 명령을 보낸다.
    func pingWatch(_ cmd: String) {
        push()
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { LocationMonitor.shared.note("워치 신호(\(cmd)) 못 보냄: 워치 연결/앱 없음"); return }
        let payload = ["cmd": cmd]
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(payload, replyHandler: { _ in
                Task { @MainActor in LocationMonitor.shared.note("워치 신호(\(cmd)) OK") }
            }, errorHandler: { e in
                WCSession.default.transferUserInfo(payload)
                Task { @MainActor in LocationMonitor.shared.note("워치 신호(\(cmd)) 실패 → 대기 전송: \(e.localizedDescription)") }
            })
        } else {
            WCSession.default.transferUserInfo(payload)
            LocationMonitor.shared.note("워치 신호(\(cmd)) 대기 전송 (워치 미연결)")
        }
    }

    private func handle(_ cmd: String) {
        switch cmd {
        case "check": LocationMonitor.shared.manualCheck()
        case "testAlarm": CameraAlert.shared.start()
        case "stop": CameraAlert.shared.dismiss()
        default: break
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.push() }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { WCSession.default.activate() }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { Task { @MainActor in self.push() } }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let cmd = message["cmd"] as? String ?? ""
        Task { @MainActor in
            self.handle(cmd)
            replyHandler(self.status())
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let cmd = message["cmd"] as? String ?? ""
        Task { @MainActor in self.handle(cmd) }
    }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let cmd = userInfo["cmd"] as? String ?? ""
        Task { @MainActor in self.handle(cmd) }
    }
}
