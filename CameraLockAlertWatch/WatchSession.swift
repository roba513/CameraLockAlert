import Foundation
import WatchConnectivity
import WatchKit
import UserNotifications

@MainActor
final class WatchSession: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchSession()
    private static let nagID = "watch-siren-nag"
    private static let nagInterval: TimeInterval = 30
    private static let nagShots = 40

    @Published var status: [String: Any] = [:]
    @Published var reachable = false
    @Published var info = ""
    @Published var localAlarm = false
    private var hapticTask: Task<Void, Never>?
    private var checkSentAt: TimeInterval = 0

    override init() {
        super.init()
        if let s = UserDefaults.standard.dictionary(forKey: "lastStatus") { status = s }
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: 표시용
    var locationText: String {
        switch status["location"] as? String {
        case "inside": return (status["place"] as? String).map { "회사 안 · \($0)" } ?? "회사 안"
        case "outside": return "회사 밖"
        default: return "알 수 없음"
        }
    }
    var cameraText: String {
        guard let u = bool("usable") else { return "기록 없음" }
        return u ? "📷 사용 가능" : "🔒 잠김"
    }
    var lastCheckText: String {
        guard let t = double("lastCheck") else { return "-" }
        return Date(timeIntervalSince1970: t).formatted(date: .omitted, time: .shortened)
    }
    var sirenOn: Bool { bool("siren") ?? false }

    // MARK: 명령
    func send(_ cmd: String) {
        let s = WCSession.default
        guard s.activationState == .activated else { info = "연결 준비 중"; return }
        if s.isReachable {
            if cmd == "check" { info = "확인 중…" } else { info = "아이폰에 요청 중…" }
            s.sendMessage(["cmd": cmd], replyHandler: { reply in
                Task { @MainActor in
                    self.apply(reply)
                    if cmd != "check" { self.info = "완료" }
                }
            }, errorHandler: { err in
                Task { @MainActor in self.info = "실패: \(err.localizedDescription)" }
            })
        } else {
            s.transferUserInfo(["cmd": cmd])
            info = "아이폰 연결 안 됨 (나중에 전달)"
        }
    }

    func check() {
        checkSentAt = Date().timeIntervalSince1970
        send("check")
    }

    func testAlarm() {
        startSiren()
        send("testAlarm")
    }

    func stopAlarm() {
        stopSiren()
        send("stop")
    }

    func startSiren() {
        if !localAlarm {
            localAlarm = true
            startHapticLoop()
            postNag()
        }
    }

    func stopSiren() {
        localAlarm = false
        hapticTask?.cancel()
        hapticTask = nil
        let ids = (1...Self.nagShots).map { "\(Self.nagID)-\($0)" } + [Self.nagID, Self.nagID + "-now"]
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    func waitForConnectivityFlush() async {
        for _ in 0..<50 {
            if !WCSession.default.hasContentPending { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func startHapticLoop() {
        hapticTask?.cancel()
        hapticTask = Task { @MainActor in
            while !Task.isCancelled && localAlarm {
                WKInterfaceDevice.current().play(.notification)
                try? await Task.sleep(nanoseconds: 700_000_000)
                WKInterfaceDevice.current().play(.failure)
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }
    }

    /// 워치가 잠들어 있어도 손목 진동이 가도록 로컬 알림을 띄운다.
    private func postNag() {
        let c = UNMutableNotificationContent()
        c.title = "카메라 잠금이 풀려 있어요"
        c.body = "회사인데 카메라를 사용할 수 있는 상태예요."
        c.sound = .default
        c.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.nagID + "-now", content: c, trigger: nil))
        for i in 1...Self.nagShots {
            let t = UNTimeIntervalNotificationTrigger(timeInterval: Self.nagInterval * TimeInterval(i), repeats: false)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "\(Self.nagID)-\(i)", content: c, trigger: t))
        }
    }

    private func handle(_ cmd: String) {
        switch cmd {
        case "siren": startSiren()
        case "stop": stopSiren()
        default: break
        }
    }

    private func apply(_ s: [String: Any]) {
        guard !s.isEmpty else { return }
        status = s
        UserDefaults.standard.set(s, forKey: "lastStatus")
        if let on = bool("siren") {
            if on { startSiren() } else { stopSiren() }
        }
        if checkSentAt > 0, let t = double("lastCheck"), t >= checkSentAt {
            info = "완료"
            checkSentAt = 0
        }
    }

    private func bool(_ key: String) -> Bool? {
        if let b = status[key] as? Bool { return b }
        if let n = status[key] as? NSNumber { return n.boolValue }
        return nil
    }
    private func double(_ key: String) -> Double? {
        if let d = status[key] as? Double { return d }
        if let n = status[key] as? NSNumber { return n.doubleValue }
        return nil
    }

    // MARK: WCSessionDelegate
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let ctx = session.receivedApplicationContext
        let r = session.isReachable
        Task { @MainActor in self.reachable = r; self.apply(ctx) }
    }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let r = session.isReachable
        Task { @MainActor in self.reachable = r }
    }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.apply(applicationContext) }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let cmd = message["cmd"] as? String ?? ""
        Task { @MainActor in self.handle(cmd) }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let cmd = message["cmd"] as? String ?? ""
        Task { @MainActor in
            self.handle(cmd)
            replyHandler([:])
        }
    }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let cmd = userInfo["cmd"] as? String ?? ""
        Task { @MainActor in self.handle(cmd) }
    }
}
