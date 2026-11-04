import SwiftUI

struct ContentView: View {
    @EnvironmentObject var m: LocationMonitor
    @EnvironmentObject var alert: CameraAlert
    @AppStorage("grayscaleDuringAlarm") private var grayscale = true
    var body: some View {
        NavigationStack {
            List {
                Section("현재 상태") {
                    if let r = m.lastResult {
                        Text(r.usable ? "📷 카메라 사용 가능 (잠금 꺼짐)" : "🔒 카메라 잠금 상태").font(.headline)
                        row("UIImagePickerController .camera", r.pickerAvailable ? "가능" : "불가")
                        row("AVCaptureDevice.default(.video)", r.defaultDevice ? "있음" : "없음")
                        row("DiscoverySession 장치 수", "\(r.discoveryCount)")
                        row("카메라 권한 상태", r.authStatus)
                    } else { Text("아직 확인 기록이 없어요") }
                    Button("지금 확인") { m.manualCheck() }
                    Button("경보 테스트") { alert.start() }
                    Toggle("경보 중 화면 흑백", isOn: $grayscale)
                    if alert.rearmPending { Text("⏰ 카메라가 아직 풀려 있어 \(Int(CameraAlert.rearmInterval))초 뒤 다시 울려요").font(.footnote).foregroundStyle(.orange) }
                }
                PlacesSection()
                Section("위치") {
                    row("구역", m.zone + (m.continuousOn ? " · 30초 연속 확인 중" : ""))
                    if let n = m.currentPlaceName { row("현재", "\(n) 안") }
                    row("위치 권한", m.authText)
                    Button("현재 위치를 새 장소로 추가") { m.setPlaceToCurrentLocation() }
                    Button("위치 권한 요청") { m.requestAuth() }
                    if !m.message.isEmpty { Text(m.message).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("최근 기록") {
                    ForEach(m.log) { r in
                        VStack(alignment: .leading) {
                            Text("\(r.date.formatted(date: .abbreviated, time: .shortened)) · \(r.trigger)").font(.subheadline)
                            Text(r.summary).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("카메라 알림")
        }
        .overlay {
            if alert.isActive { SirenOverlay { alert.dismiss() } }
        }
        .grayscale(grayscale && alert.warning ? 1 : 0)
    }
    func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).font(.footnote); Spacer(); Text(v).font(.footnote).foregroundStyle(.secondary) }
    }
}

struct SirenOverlay: View {
    var onStop: () -> Void
    @State private var pulse = false
    var body: some View {
        ZStack {
            Color.red.opacity(pulse ? 1 : 0.85).ignoresSafeArea()
            VStack(spacing: 24) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(.white)
                Text("카메라 잠금이 풀려 있어요")
                    .font(.title.bold())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text("회사인데 카메라를 사용할 수 있는 상태예요.\n보안 프로그램을 확인하세요.")
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.9))
                    .multilineTextAlignment(.center)
                Button(action: onStop) {
                    Text("확인")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(.white)
                        .foregroundStyle(.red)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .padding(.horizontal, 32)
                .padding(.top, 12)
            }
            .padding()
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}
