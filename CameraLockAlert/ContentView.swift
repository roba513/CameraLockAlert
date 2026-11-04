import SwiftUI
import UIKit

let logCopyCharLimit = 2_000

struct ContentView: View {
    @EnvironmentObject var m: LocationMonitor
    @EnvironmentObject var alert: CameraAlert
    @AppStorage("grayscaleDuringAlarm") private var grayscale = true
    @State private var showLogs = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    StatusCard().environmentObject(m).environmentObject(alert)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                PlacesSection()
                Section {
                    Button { showLogs = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath").foregroundStyle(Color.accentColor)
                            Text("최근 기록 확인하기").foregroundStyle(.white)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .overlay {
            if alert.isActive { SirenOverlay { alert.dismiss() } }
        }
        .grayscale(grayscale && alert.warning ? 1 : 0)
        .sheet(isPresented: $showLogs) { RecentLogsSheet().environmentObject(m) }
    }
    func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).font(.footnote); Spacer(); Text(v).font(.footnote).foregroundStyle(.secondary) }
    }
}

struct StatusCard: View {
    @EnvironmentObject var m: LocationMonitor
    @EnvironmentObject var alert: CameraAlert
    enum Tone { case danger, safe, idle }
    var usable: Bool? { m.lastResult?.usable }
    var tone: Tone {
        guard m.zone == "안", let u = usable else { return .idle }
        return u ? .danger : .safe
    }
    var tint: Color { switch tone { case .danger: .red; case .safe: .green; case .idle: .gray } }
    var title: String {
        guard let u = usable else { return "아직 확인 전" }
        return u ? "카메라 잠금 꺼짐" : "카메라 잠금 켜짐"
    }
    var subtitle: String {
        switch (m.zone, usable) {
        case ("안", true): return "회사 안이에요 · 잠금을 켜 주세요"
        case ("안", false): return "회사 안 · 안전해요"
        case ("안", nil): return "회사 안 · 지금 확인을 눌러 주세요"
        case ("근처", _): return "회사 근처 · 30초마다 확인 중"
        default: return "회사 밖이라 경보 없음"
        }
    }
    var zoneLabel: String { m.zone == "안" ? "회사 안" : m.zone == "근처" ? "회사 근처" : "회사 밖" }
    func distance(_ d: Double) -> String { d >= 1000 ? String(format: "%.1fkm", d / 1000) : "\(Int(d))m" }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 10) {
                ZStack {
                    Circle().fill(.white.opacity(0.12)).frame(width: 84, height: 84)
                    Circle().stroke(.white.opacity(0.25), lineWidth: 1).frame(width: 84, height: 84)
                    Image(systemName: usable == false ? "lock.fill" : usable == true ? "lock.open.fill" : "questionmark")
                        .font(.system(size: 36, weight: .semibold)).foregroundStyle(.white)
                }
                Text(title).font(.title2.bold()).foregroundStyle(.white)
                Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                HStack(spacing: 8) {
                    pill(Label(zoneLabel, systemImage: "mappin.and.ellipse"))
                    if let n = m.nearestPlace { pill(Text("\(n.name)까지 \(distance(n.meters))")) }
                }
                if alert.rearmPending {
                    Text("⏰ \(Int(CameraAlert.rearmInterval))초 뒤 다시 울려요").font(.footnote.bold()).foregroundStyle(.white)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24).padding(.horizontal, 16)
            .background(
                LinearGradient(colors: [tint.opacity(0.75), tint.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .animation(.easeInOut, value: tone)

            HStack(spacing: 10) {
                Button { m.manualCheck() } label: {
                    Text("지금 확인").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.roundedRectangle(radius: 14))
                Button { alert.start() } label: {
                    Text("경보 테스트").font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity).padding(.vertical, 12)
                }
                .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 14))
            }
        }
    }
    func pill<V: View>(_ v: V) -> some View {
        v.font(.footnote.weight(.medium)).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.black.opacity(0.25), in: Capsule())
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

struct RecentLogsSheet: View {
    @EnvironmentObject var m: LocationMonitor
    @Environment(\.dismiss) private var dismiss
    @State private var copiedText: String?
    var body: some View {
        NavigationStack {
            List {
                if m.log.isEmpty { Text("아직 기록이 없어요").foregroundStyle(.secondary) }
                ForEach(m.log) { r in
                    VStack(alignment: .leading) {
                        Text("\(r.date.formatted(date: .abbreviated, time: .shortened)) · \(r.trigger)").font(.subheadline)
                        if !r.summaryDuplicatesTrigger { Text(r.summary).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            .navigationTitle("최근 기록")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("복사하기") { copy() } }
            }
            .overlay(alignment: .bottom) {
                if let t = copiedText {
                    Text(t).font(.footnote.bold()).padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule()).padding(.bottom, 24)
                        .transition(.opacity)
                }
            }
        }
    }
    private func copy() {
        var out = ""
        var count = 0
        for r in m.log { // 이미 최신순
            let ts = r.date.formatted(date: .numeric, time: .standard)
            var line = "\(ts) · \(r.trigger)"
            if !r.summaryDuplicatesTrigger { line += " · \(r.summary)" }
            let add = (out.isEmpty ? "" : "\n") + line
            if out.count + add.count > logCopyCharLimit { break }
            out += add
            count += 1
        }
        UIPasteboard.general.string = out
        withAnimation { copiedText = "복사됨 (\(count)개 항목)" }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { withAnimation { copiedText = nil } }
    }
}

extension CameraCheckResult {
    /// 📣 기록은 trigger가 "📣 " + summary 라서 같은 문장이 두 번 나오지 않게 비교
    var summaryDuplicatesTrigger: Bool {
        let t = trigger.hasPrefix("📣 ") ? String(trigger.dropFirst(2)) : trigger
        return summary == trigger || summary == t
    }
}
