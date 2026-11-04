import Foundation
import SwiftUI
import UIKit
import AudioToolbox
import UserNotifications
import AppIntents
#if canImport(AlarmKit)
import AlarmKit
#endif

@MainActor
final class CameraAlert: ObservableObject {
    static let shared = CameraAlert()
    private static let nagID = "camera-unlocked-nag"
    private static let activeKey = "sirenActive"
    private static let alarmIDKey = "sirenAlarmID"

    /// 재경보·반복 알림 간격 (초). iOS 반복 트리거는 60초 이상만 허용해서 단발을 이어 건다.
    static let rearmInterval: TimeInterval = 10
    private static let nagShots = 60   // 10초 × 60 = 10분, 즉시 알림 포함 61개 < iOS 대기 알림 64개 한도
    private static let rearmKey = "sirenRearmPending"
    private static let repeatNagID = "camera-unlocked-repeat"

    @Published var isActive = false
    /// 경보를 껐지만 카메라가 아직 풀려 있어 재경보가 예약된 상태
    @Published var rearmPending = false
    var warning: Bool { isActive || rearmPending }
    private var vibrateTask: Task<Void, Never>?
    private let d = UserDefaults.standard

    private init() {
        rearmPending = d.bool(forKey: Self.rearmKey)
        if d.bool(forKey: Self.activeKey) {
            isActive = true
            startVibrateLoop()
        }
    }

    func prepare() {
        Task { await requestAlarmAuth() }
    }

    private var placeLabel: String { LocationMonitor.shared.currentPlaceName ?? "등록 장소" }

    /// 백그라운드에서 비동기 작업(AlarmKit 예약 등)이 끝나기 전에 앱이 정지되지 않도록 보호
    private func protected(_ name: String, _ work: @escaping @MainActor () async -> Void) {
        var bg: UIBackgroundTaskIdentifier = .invalid
        bg = UIApplication.shared.beginBackgroundTask(withName: name) {
            UIApplication.shared.endBackgroundTask(bg); bg = .invalid
        }
        Task { @MainActor in
            await work()
            if bg != .invalid { UIApplication.shared.endBackgroundTask(bg); bg = .invalid }
        }
    }
    private func immediateNotification() {
        let c = UNMutableNotificationContent()
        c.title = "카메라 잠금이 풀려 있어요"
        c.body = "등록된 장소 안인데 카메라를 사용할 수 있어요. 보안 프로그램을 확인하세요."
        c.sound = .defaultCritical
        c.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.nagID + "-now", content: c, trigger: nil)) { err in
            Task { @MainActor in LocationMonitor.shared.note(err.map { "알림 실패: \($0.localizedDescription)" } ?? "알림 보냄 OK (즉시)") }
        }
    }

    func start() {
        immediateNotification()
        setRearm(false)
        cancelRepeatingNag()
        startRepeatingNag()
        isActive = true
        d.set(true, forKey: Self.activeKey)
        UIApplication.shared.isIdleTimerDisabled = true
        startVibrateLoop()
        PhoneSession.shared.pingWatch("siren")
        protected("alarm-start") { await self.scheduleSystemAlarm() }
    }

    private func setRearm(_ v: Bool) { rearmPending = v; d.set(v, forKey: Self.rearmKey) }

    /// 사용자가 경보를 끔(앱 확인 버튼 / AlarmKit 정지): 다시 확인해서 여전히 풀려 있으면 5분 뒤 재경보
    func dismiss() {
        silence()
        let lm = LocationMonitor.shared
        let r = lm.runCheck(trigger: "경보 끈 뒤 재확인", notify: false)
        if r.usable && lm.insideAnyPlace {
            setRearm(true)
            startRepeatingNag()
            Task { await scheduleSystemAlarm(after: Self.rearmInterval) }
        } else {
            stop()
        }
    }

    /// 백그라운드/포그라운드 재확인 결과 반영
    func applyRecheck(usable: Bool, inside: Bool) {
        if !usable || !inside {
            if warning || hasNag { stop() }
            return
        }
        // 풀려 있고 장소 안: 반복 알림 유지, 울리는 중/예약된 알람이 없으면 재경보 예약
        startRepeatingNag()
        if !warning {
            setRearm(true)
            protected("alarm-rearm") { await self.scheduleSystemAlarm(after: Self.rearmInterval) }
        }
    }
    private var hasNag: Bool { d.bool(forKey: "repeatNagOn") }

    func startRepeatingNag() {
        // 매번 다시 채움: 같은 id라 기존 대기 알림을 대체 (최대 nagShots개)
        d.set(true, forKey: "repeatNagOn")
        let c = UNMutableNotificationContent()
        c.title = "카메라 잠금이 아직 풀려 있어요"
        c.body = "등록된 장소 안인데 카메라를 사용할 수 있어요. 보안 프로그램을 확인하세요."
        c.sound = .default
        c.interruptionLevel = .timeSensitive
        for i in 1...Self.nagShots {
            let t = UNTimeIntervalNotificationTrigger(timeInterval: Self.rearmInterval * TimeInterval(i), repeats: false)
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "\(Self.repeatNagID)-\(i)", content: c, trigger: t))
        }
        let n = Self.nagShots
        UNUserNotificationCenter.current().getPendingNotificationRequests { reqs in
            let pending = reqs.filter { $0.identifier.hasPrefix(Self.repeatNagID) }.count
            Task { @MainActor in LocationMonitor.shared.note("반복 알림 \(n)개 예약 (대기 \(pending)개)") }
        }
    }
    func cancelRepeatingNag() {
        d.set(false, forKey: "repeatNagOn")
        let ids = (1...Self.nagShots).map { "\(Self.repeatNagID)-\($0)" } + [Self.repeatNagID]
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// 진동·현재 알람만 멈춤 (반복 알림/재경보 상태 유지)
    private func silence() {
        isActive = false
        d.set(false, forKey: Self.activeKey)
        UIApplication.shared.isIdleTimerDisabled = false
        vibrateTask?.cancel()
        vibrateTask = nil
        PhoneSession.shared.pingWatch("stop")
        Task { await cancelSystemAlarm() }
    }

    /// 완전 종료: 카메라 잠김 확인 또는 모든 장소 밖
    func stop() {
        setRearm(false)
        cancelRepeatingNag()
        isActive = false
        d.set(false, forKey: Self.activeKey)
        UIApplication.shared.isIdleTimerDisabled = false
        vibrateTask?.cancel()
        vibrateTask = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.nagID, Self.nagID + "-now"])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.nagID, Self.nagID + "-now"])
        PhoneSession.shared.pingWatch("stop")
        Task { await cancelSystemAlarm() }
    }

    private func startVibrateLoop() {
        vibrateTask?.cancel()
        vibrateTask = Task { @MainActor in
            while !Task.isCancelled && isActive {
                AudioServicesPlayAlertSound(SystemSoundID(kSystemSoundID_Vibrate))
                AudioServicesPlayAlertSound(1005)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func requestAlarmAuth() async {
        #if canImport(AlarmKit)
        if #available(iOS 26.1, *) {
            _ = try? await AlarmManager.shared.requestAuthorization()
        }
        #endif
    }

    private func scheduleSystemAlarm(after delay: TimeInterval = 1) async {
        #if canImport(AlarmKit)
        if #available(iOS 26.1, *) {
            do {
                let state = try await AlarmManager.shared.requestAuthorization()
                guard state == .authorized else {
                    LocationMonitor.shared.note("알람 권한 없음: \(state) → 알림으로 대체")
                    scheduleNag()
                    return
                }
                await cancelSystemAlarm()
                let id = UUID()
                d.set(id.uuidString, forKey: Self.alarmIDKey)
                let alert = AlarmPresentation.Alert(
                    title: "카메라 잠금이 풀려 있어요",
                    secondaryButton: AlarmButton(text: "앱 열기", textColor: .white, systemImageName: "exclamationmark.triangle.fill"),
                    secondaryButtonBehavior: .custom
                )
                let attributes = AlarmAttributes(
                    presentation: AlarmPresentation(alert: alert),
                    metadata: CameraAlarmMetadata(),
                    tintColor: .red
                )
                let config = AlarmManager.AlarmConfiguration.alarm(
                    schedule: .fixed(Date.now.addingTimeInterval(delay)),
                    attributes: attributes,
                    stopIntent: StopCameraAlertIntent(alarmID: id.uuidString),
                    secondaryIntent: OpenCameraAlertIntent(),
                    sound: .default
                )
                _ = try await AlarmManager.shared.schedule(id: id, configuration: config)
                LocationMonitor.shared.note("알람 예약 OK +\(Int(delay))s (\(UIApplication.shared.applicationState == .background ? "백그라운드" : "앱 켜짐"))")
                return
            } catch {
                LocationMonitor.shared.note("알람 예약 실패 (\(UIApplication.shared.applicationState == .background ? "백그라운드" : "앱 켜짐")): \(error.localizedDescription)")
            }
        }
        #endif
        scheduleNag()
    }

    private func cancelSystemAlarm() async {
        #if canImport(AlarmKit)
        if #available(iOS 26.1, *), let s = d.string(forKey: Self.alarmIDKey), let id = UUID(uuidString: s) {
            try? AlarmManager.shared.stop(id: id)
            try? AlarmManager.shared.cancel(id: id)
        }
        #endif
        d.removeObject(forKey: Self.alarmIDKey)
    }

    /// AlarmKit를 쓸 수 없을 때: 즉시 1회 + 시간 민감 알림.
    private func scheduleNag() {
        let c = UNMutableNotificationContent()
        c.title = "카메라 잠금이 풀려 있어요"
        c.body = "회사인데 카메라를 사용할 수 있는 상태예요. 지금 확인하세요."
        c.sound = .default
        c.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.nagID + "-now", content: c, trigger: nil)) { err in
            Task { @MainActor in LocationMonitor.shared.note(err.map { "알림 실패(대체): \($0.localizedDescription)" } ?? "알림 보냄 OK (알람 대체)") }
        }
        startRepeatingNag()
    }
}

#if canImport(AlarmKit)
@available(iOS 26.1, *)
struct CameraAlarmMetadata: AlarmMetadata {}
#endif

struct StopCameraAlertIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "경보 끄기"
    @Parameter(title: "Alarm ID")
    var alarmID: String
    init() { alarmID = "" }
    init(alarmID: String) { self.alarmID = alarmID }
    func perform() async throws -> some IntentResult {
        await CameraAlert.shared.dismiss()
        return .result()
    }
}

struct OpenCameraAlertIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "앱 열기"
    static var openAppWhenRun = true
    func perform() async throws -> some IntentResult { .result() }
}
