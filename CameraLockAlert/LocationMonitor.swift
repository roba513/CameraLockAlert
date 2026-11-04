import Foundation
import CoreLocation
import UserNotifications

struct Place: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var latitude: Double
    var longitude: Double
    var radius: Double
    /// 반경 바깥 '근처' 링 폭(m)
    var near: Double = 500
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

extension Place {
    enum CodingKeys: String, CodingKey { case id, name, latitude, longitude, radius, near }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decode(String.self, forKey: .name)
        latitude = try c.decode(Double.self, forKey: .latitude)
        longitude = try c.decode(Double.self, forKey: .longitude)
        radius = try c.decode(Double.self, forKey: .radius)
        near = try c.decodeIfPresent(Double.self, forKey: .near) ?? 500
    }
    var nearID: String { id + ".near" }
    var outerRadius: Double { radius + near }
}

final class LocationMonitor: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LocationMonitor()
    static let maxPlaces = 10   // 장소당 조건 2개(안/근처), iOS 한도 20
    // 경기도 화성시 삼성1로 284-26 근처
    static let defaultLat = 37.2225
    static let defaultLon = 127.0751

    private let manager = CLLocationManager()
    private let d = UserDefaults.standard
    private var pendingSetHereID: String? = nil
    private var pendingManualCheck = false
    private var manualAtOffice: Bool? = nil

    @Published var places: [Place] = []
    @Published var authText = ""
    @Published var log: [CameraCheckResult] = []
    @Published var lastResult: CameraCheckResult?
    @Published var message = ""
    /// 상태 카드용: 가장 가까운 장소와 거리(m)
    @Published var nearestPlace: (name: String, meters: Double)? = nil
    /// 현재 안에 있는 장소 이름 (없으면 nil)
    @Published var currentPlaceName: String?
    /// 현재 구역: 밖/근처/안
    @Published var zone = "밖"
    @Published var continuousOn = false
    private var lastUsable: Bool? = nil
    private var lastContinuousCheck = Date.distantPast
    private var continuousTimer: Timer?
    private var serviceSession: AnyObject?
    private var bgActivitySession: AnyObject?
    static let continuousInterval: TimeInterval = 30   // 근처
    static let insideUnlockedInterval: TimeInterval = 10   // 안 + 카메라 풀림

    override init() {
        super.init()
        if let data = d.data(forKey: "places"), let p = try? JSONDecoder().decode([Place].self, from: data), !p.isEmpty {
            places = p
        } else {
            // v1.0 단일 회사 위치 마이그레이션 (기존 region id "office" 유지)
            let lat = d.object(forKey: "lat") as? Double ?? Self.defaultLat
            let lon = d.object(forKey: "lon") as? Double ?? Self.defaultLon
            let rad = d.object(forKey: "radius") as? Double ?? 200
            places = [Place(id: "office", name: "회사", latitude: lat, longitude: lon, radius: rad)]
            savePlaces()
        }
        if let data = d.data(forKey: "log"), let l = try? JSONDecoder().decode([CameraCheckResult].self, from: data) { log = l }
        manager.delegate = self
        // iOS 18+: 백그라운드에서도 CLMonitor/위치 이벤트를 받도록 '항상' 서비스 세션 유지
        if #available(iOS 18.0, *) { serviceSession = CLServiceSession(authorization: .always) }
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        updateAuthText()
        recomputeAggregate()
        requestAuth()
        if isAuthorized { startMonitoring() }
    }

    // MARK: 장소 관리
    private func savePlaces() {
        if let data = try? JSONEncoder().encode(places) { d.set(data, forKey: "places") }
    }
    func upsert(_ p: Place) {
        if let i = places.firstIndex(where: { $0.id == p.id }) { places[i] = p }
        else { guard places.count < Self.maxPlaces else { message = "장소는 최대 \(Self.maxPlaces)개까지예요"; return }; places.append(p) }
        savePlaces(); startMonitoring()
        message = "‘\(p.name)’ 저장됨"; refreshNearestPlace()
    }
    func delete(at offsets: IndexSet) {
        places.remove(atOffsets: offsets)
        savePlaces(); startMonitoring(); refreshNearestPlace()
        if places.isEmpty {
            currentPlaceName = nil
            Task { @MainActor in CameraAlert.shared.stop() }
        }
    }
    func delete(id: String) {
        places.removeAll { $0.id == id }
        savePlaces(); startMonitoring(); refreshNearestPlace()
        if places.isEmpty {
            currentPlaceName = nil
            Task { @MainActor in CameraAlert.shared.stop() }
        }
    }
    func place(id: String) -> Place? { places.first { $0.id == id } }

    private var isAuthorized: Bool {
        let s = manager.authorizationStatus
        return s == .authorizedAlways || s == .authorizedWhenInUse
    }

    func requestAuth() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    static let monitorName = "CameraLockAlertMonitor"
    private var monitor: CLMonitor?
    private var eventTask: Task<Void, Never>?
    private var setupTask: Task<Void, Never>?

    // 장소별 상태 저장
    private var states: [String: String] {
        get { d.dictionary(forKey: "placeStates") as? [String: String] ?? [:] }
        set { d.set(newValue, forKey: "placeStates") }
    }

    /// 전체 상태: 하나라도 안이면 satisfied (PhoneSession/워치 호환용 lastRegionState)
    private func recomputeAggregate() {
        let st = states
        let inside = places.filter { st[$0.id] == "satisfied" }
        if !inside.isEmpty { d.set("satisfied", forKey: "lastRegionState") }
        else if places.contains(where: { st[$0.id] != nil }) { d.set("unsatisfied", forKey: "lastRegionState") }
        else { d.removeObject(forKey: "lastRegionState") }
        let name = inside.first?.name
        let nearAny = places.contains { st[$0.nearID] == "satisfied" }
        let z = !inside.isEmpty ? "안" : (nearAny ? "근처" : "밖")
        DispatchQueue.main.async { self.currentPlaceName = name; self.zone = z; self.refreshContinuousMode() }
    }

    func startMonitoring(reset: Bool = false) {
        let snapshot = places
        let prev = setupTask
        setupTask = Task { @MainActor in
            _ = await prev?.value
            if self.monitor == nil {
                let m = await CLMonitor(Self.monitorName)
                self.monitor = m
                self.eventTask = Task { await self.listen(m) }
            }
            guard let m = self.monitor else { return }
            let wanted = Set(snapshot.prefix(Self.maxPlaces).flatMap { [$0.id, $0.nearID] })
            // 삭제된 장소 제거
            for id in await m.identifiers where !wanted.contains(id) {
                await m.remove(id)
                var st = self.states; st[id] = nil; self.states = st
                self.logRegion("condition removed \(id)")
            }
            for p in snapshot.prefix(Self.maxPlaces) {
                var needAdd = reset
                if let rec = await m.record(for: p.id),
                   let c = rec.condition as? CLMonitor.CircularGeographicCondition {
                    if abs(c.center.latitude - p.latitude) > 1e-6 || abs(c.center.longitude - p.longitude) > 1e-6 || abs(c.radius - p.radius) > 0.5 { needAdd = true }
                } else { needAdd = true }
                if needAdd {
                    await m.remove(p.id)
                    var st = self.states; st[p.id] = nil; self.states = st
                    let cond = CLMonitor.CircularGeographicCondition(center: p.coordinate, radius: p.radius)
                    await m.add(cond, identifier: p.id)
                    self.logRegion("condition added \(p.name) \(p.latitude),\(p.longitude) r=\(Int(p.radius))")
                }
                var needNear = reset
                if let rec = await m.record(for: p.nearID),
                   let c = rec.condition as? CLMonitor.CircularGeographicCondition {
                    if abs(c.center.latitude - p.latitude) > 1e-6 || abs(c.center.longitude - p.longitude) > 1e-6 || abs(c.radius - p.outerRadius) > 0.5 { needNear = true }
                } else { needNear = true }
                if needNear {
                    await m.remove(p.nearID)
                    var st = self.states; st[p.nearID] = nil; self.states = st
                    await m.add(CLMonitor.CircularGeographicCondition(center: p.coordinate, radius: p.outerRadius), identifier: p.nearID)
                    self.logRegion("near condition added \(p.name) r=\(Int(p.outerRadius))")
                }
            }
            self.recomputeAggregate()
            if self.message.isEmpty || self.message.hasPrefix("지역") { self.message = "장소 \(snapshot.count)곳 감지 중" }
        }
    }

    private func listen(_ m: CLMonitor) async {
        do {
            for try await ev in await m.events {
                let id = ev.identifier, st = ev.state
                await MainActor.run { self.handle(id: id, state: st) }
            }
        } catch {
            let ns = error as NSError
            await MainActor.run {
                self.d.set("\(ns.domain) \(ns.code) \(ns.localizedDescription)", forKey: "lastRegionError")
                self.message = "지역 감지 실패: \(error.localizedDescription)"
                self.logRegion("events error \(ns.domain) \(ns.code)")
            }
        }
    }

    private func stateName(_ s: CLMonitor.Event.State) -> String {
        switch s {
        case .satisfied: return "satisfied"
        case .unsatisfied: return "unsatisfied"
        case .unknown: return "unknown"
        case .unmonitored: return "unmonitored"
        @unknown default: return "other"
        }
    }

    @MainActor private func handle(id: String, state: CLMonitor.Event.State) {
        if id.hasSuffix(".near") {
            guard let p = places.first(where: { $0.nearID == id }) else { return }
            var st = states
            let prev = st[id]; let cur = stateName(state)
            if cur != "unmonitored" { st[id] = cur; states = st }
            recomputeAggregate()
            logRegion("near \(p.name) \(prev ?? "nil") -> \(cur)")
            return
        }
        guard let p = place(id: id) else { return }
        var st = states
        let prev = st[id]   // nil = 첫 판정
        let cur = stateName(state)
        if cur != "unmonitored" { st[id] = cur; states = st }
        recomputeAggregate()
        let anyInside = places.contains { st[$0.id] == "satisfied" }
        var action = "none"
        switch state {
        case .satisfied:
            message = "현재 위치: 회사 안 (\(p.name))"
            if prev != nil && prev != "satisfied" { action = "enter"; runCheck(trigger: "\(p.name) 도착", notify: true, atPlace: true) }
        case .unsatisfied:
            message = anyInside ? "현재 위치: 회사 안 (\(places.first { st[$0.id] == "satisfied" }?.name ?? ""))" : "현재 위치: 회사 밖"
            if prev == "satisfied" || prev == "unknown" {
                action = "exit"
                if anyInside {
                    runCheck(trigger: "\(p.name) 퇴근", notify: false, atPlace: true)
                } else {
                    runCheck(trigger: "\(p.name) 퇴근", notify: true, atPlace: false)
                    Task { @MainActor in CameraAlert.shared.stop() }
                }
            }
        default:
            message = cur == "unmonitored" ? "지역 감지 불가 (이 기기에서 지원 안 됨)" : "현재 위치: 알 수 없음 (\(p.name))"
        }
        logRegion("state \(p.name) \(prev ?? "nil") -> \(cur) action=\(action)")
    }

    static let logCap = 200
    /// 최근 기록에 알림/경보 전달 항목 추가
    func note(_ text: String) {
        let r = CameraCheckResult(trigger: "📣 " + text, pickerAvailable: false, defaultDevice: false, discoveryCount: 0, authStatus: "", note: text)
        DispatchQueue.main.async {
            self.log.insert(r, at: 0)
            if self.log.count > Self.logCap { self.log.removeLast(self.log.count - Self.logCap) }
            if let data = try? JSONEncoder().encode(self.log) { self.d.set(data, forKey: "log") }
        }
        logRegion("note \(text)")
    }
    /// 다음 깨어날 때: 그 사이 실제로 표시된 알림 확인
    func checkDelivered() {
        let since = d.object(forKey: "deliveredCheckedAt") as? Date ?? .distantPast
        d.set(Date(), forKey: "deliveredCheckedAt")
        UNUserNotificationCenter.current().getDeliveredNotifications { list in
            let new = list.filter { $0.date > since }
            guard !new.isEmpty else { return }
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
            let times = new.map(\.date).sorted()
            self.note("알림 표시됨 \(new.count)건 (\(f.string(from: times.first!))~\(f.string(from: times.last!)))")
        }
    }

    func logRegion(_ text: String) {
        let f = ISO8601DateFormatter(); f.timeZone = .current
        var arr = d.stringArray(forKey: "regionEvents") ?? []
        arr.insert("\(f.string(from: Date())) \(text)", at: 0)
        if arr.count > 50 { arr = Array(arr.prefix(50)) }
        d.set(arr, forKey: "regionEvents")
        print("[Region] \(text)")
    }

    var insideAnyPlace: Bool { d.string(forKey: "lastRegionState") == "satisfied" || currentPlaceName != nil }

    /// 백그라운드(유의미한 위치 변경/BG 새로고침)·포그라운드 재확인
    func backgroundRecheck(_ reason: String, location: CLLocation? = nil) {
        DispatchQueue.main.async {
            var inside = self.insideAnyPlace
            if let loc = location {
                let hit = self.places.first { loc.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) <= $0.radius }
                inside = hit != nil
                if let h = hit { self.currentPlaceName = h.name }
            }
            let warn = CameraAlert.shared.warning
            guard inside || warn else { return }
            let r = self.runCheck(trigger: reason, notify: false)
            CameraAlert.shared.applyRecheck(usable: r.usable, inside: inside)
        }
    }

    /// "지금 확인": 현재 위치를 받아 등록된 장소 중 하나라도 반경 안인지 계산
    func manualCheck() {
        pendingManualCheck = true
        message = "현재 위치 확인 중…"
        manager.requestLocation()
    }

    /// 해당 장소(없으면 새 장소)를 현재 위치로 설정
    func setPlaceToCurrentLocation(id: String? = nil) {
        pendingSetHereID = id ?? UUID().uuidString
        message = "현재 위치 확인 중…"
        manager.requestLocation()
    }

    @discardableResult
    func runCheck(trigger: String, notify: Bool, atPlace: Bool? = nil) -> CameraCheckResult {
        let r = CameraChecker.check(trigger: trigger)
        DispatchQueue.main.async {
            self.lastResult = r
            self.log.insert(r, at: 0)
            if self.log.count > Self.logCap { self.log.removeLast(self.log.count - Self.logCap) }
            if let data = try? JSONEncoder().encode(self.log) { self.d.set(data, forKey: "log") }
        }
        let atOffice = atPlace ?? manualAtOffice ?? (d.string(forKey: "lastRegionState") == "satisfied")
        if !r.usable {
            DispatchQueue.main.async { if CameraAlert.shared.warning { CameraAlert.shared.stop() } else { CameraAlert.shared.cancelRepeatingNag() } }
        }
        if notify && r.usable && atOffice {
            DispatchQueue.main.async { CameraAlert.shared.start() }
        } else if notify && r.usable {
            let c = UNMutableNotificationContent()
            c.title = "카메라 잠금이 풀려 있어요"
            c.body = "\(trigger) 중인데 카메라를 사용할 수 있는 상태예요. 보안 프로그램을 확인하세요."
            c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) { err in
                DispatchQueue.main.async { self.logRegion("notification added (\(trigger)) err=\(err.map { "\($0)" } ?? "nil")") }
            }
        }
        DispatchQueue.main.async {
            self.lastUsable = r.usable
            self.refreshContinuousMode()
            self.logRegion("runCheck \(trigger) usable=\(r.usable) atOffice=\(atOffice)")
        }
        return r
    }

    private func updateAuthText() {
        switch manager.authorizationStatus {
        case .authorizedAlways: authText = "항상 허용 ✅"
        case .authorizedWhenInUse: authText = "앱 사용 중에만 ⚠️ ('항상'으로 바꿔주세요)"
        case .denied: authText = "거부됨 ❌"
        case .restricted: authText = "제한됨 ❌"
        case .notDetermined: authText = "미설정"
        @unknown default: authText = "알 수 없음"
        }
    }

    // MARK: CLLocationManagerDelegate
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async { self.updateAuthText() }
        if manager.authorizationStatus == .authorizedWhenInUse { manager.requestAlwaysAuthorization() }
        if isAuthorized { startMonitoring() }
        if manager.authorizationStatus == .authorizedAlways { manager.startMonitoringSignificantLocationChanges() }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        if pendingManualCheck {
            pendingManualCheck = false
            DispatchQueue.main.async {
                let ds = self.places.map { ($0, loc.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))) }
                let inside = ds.filter { $0.1 <= $0.0.radius }.min { $0.1 < $1.1 }
                let nearest = ds.min { $0.1 < $1.1 }
                self.manualAtOffice = inside != nil
                let r = self.runCheck(trigger: inside.map { "수동 확인 (\($0.0.name))" } ?? "수동 확인", notify: true)
                self.manualAtOffice = nil
                self.currentPlaceName = inside?.0.name
                self.nearestPlace = (inside ?? nearest).map { ($0.0.name, $0.1) }
                if let i = inside {
                    self.message = "\(i.0.name)까지 \(Int(i.1))m · 회사 안 (\(i.0.name))" + (r.usable ? "" : " · 카메라 잠금 상태라 경보 없음")
                } else if let n = nearest {
                    self.message = "가장 가까운 \(n.0.name)까지 \(Int(n.1))m · 회사 밖"
                } else { self.message = "등록된 장소가 없어요 · 회사 밖" }
            }
            return
        }
        if pendingSetHereID == nil && continuousOn {
            DispatchQueue.main.async { self.continuousTick(location: loc) }
            return
        }
        guard let target = pendingSetHereID else {
            backgroundRecheck("위치 변경 재확인", location: loc)
            return
        }
        pendingSetHereID = nil
        DispatchQueue.main.async {
            if var p = self.place(id: target) {
                p.latitude = loc.coordinate.latitude; p.longitude = loc.coordinate.longitude
                self.upsert(p)
                self.message = "‘\(p.name)’을 현재 위치로 설정했어요."
            } else {
                self.upsert(Place(id: target, name: "장소 \(self.places.count + 1)", latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude, radius: 200))
                self.message = "현재 위치를 새 장소로 추가했어요."
            }
        }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let wasManual = pendingManualCheck
        pendingManualCheck = false
        DispatchQueue.main.async {
            self.message = "위치 오류: \(error.localizedDescription)"; self.pendingSetHereID = nil
            if wasManual { self.runCheck(trigger: "수동 확인", notify: true) }
        }
    }

    // MARK: 근처/안 연속 확인 (근처 30초, 안+풀림 10초 제한)
    /// 근처이거나, 안인데 카메라가 풀려 있으면 연속 위치 수신
    @MainActor func refreshContinuousMode() {
        let want = zone == "근처" || (zone == "안" && lastUsable != false)
        if want && !continuousOn && manager.authorizationStatus == .authorizedAlways { startContinuous() }
        else if !want && continuousOn { stopContinuous() }
    }
    @MainActor private func startContinuous() {
        continuousOn = true
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = kCLDistanceFilterNone
        if #available(iOS 17.0, *) { bgActivitySession = CLBackgroundActivitySession() }
        manager.startUpdatingLocation()
        continuousTimer?.invalidate()
        continuousTimer = Timer.scheduledTimer(withTimeInterval: Self.insideUnlockedInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.continuousTick(location: self?.manager.location) }
        }
        logRegion("continuous ON (zone=\(zone))")
    }
    @MainActor private func stopContinuous() {
        continuousOn = false
        manager.stopUpdatingLocation()
        if #available(iOS 17.0, *) { (bgActivitySession as? CLBackgroundActivitySession)?.invalidate() }
        bgActivitySession = nil
        manager.allowsBackgroundLocationUpdates = true   // 지역/유의미 변경용 유지
        continuousTimer?.invalidate(); continuousTimer = nil
        logRegion("continuous OFF (zone=\(zone))")
    }
    @MainActor private func continuousTick(location: CLLocation?) {
        guard continuousOn else { return }
        let interval = (zone == "안" && lastUsable != false) ? Self.insideUnlockedInterval : Self.continuousInterval
        guard Date().timeIntervalSince(lastContinuousCheck) >= interval - 1 else { return }
        lastContinuousCheck = Date()
        checkDelivered()
        var z = zone
        if let loc = location {
            let ds = places.prefix(Self.maxPlaces).map { ($0, loc.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))) }
            if let i = ds.first(where: { $0.1 <= $0.0.radius }) { z = "안"; currentPlaceName = i.0.name }
            else if ds.contains(where: { $0.1 <= $0.0.outerRadius }) { z = "근처"; currentPlaceName = nil }
            else { z = "밖"; currentPlaceName = nil }
            zone = z
        }
        let r = runCheck(trigger: z == "안" ? "안 연속 확인" : "근처 연속 확인", notify: false, atPlace: z == "안")
        CameraAlert.shared.applyRecheck(usable: r.usable, inside: z == "안")
    }

    /// 지도 편집 화면에서 현재 위치 좌표만 받아오기
    func currentCoordinate() -> CLLocationCoordinate2D? { manager.location?.coordinate }
    /// 장소가 바뀌면 상태 카드의 거리 태그를 다시 계산 (지운 장소 이름이 남지 않게)
    func refreshNearestPlace() {
        guard let loc = manager.location else { nearestPlace = nil; return }
        nearestPlace = places
            .map { ($0.name, loc.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))) }
            .min { $0.1 < $1.1 }
            .map { (name: $0.0, meters: $0.1) }
    }
}
