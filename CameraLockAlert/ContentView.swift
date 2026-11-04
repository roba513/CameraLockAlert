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
                Section("현재 상태") {
                    if let r = m.lastResult {
                        Text(r.usable ? "📷 카메라 사용 가능 (잠금 꺼짐)" : "🔒 카메라 잠금 상태").font(.headline)
                    } else { Text("아직 확인 기록이 없어요") }
                    row("구역", m.zone + (m.continuousOn ? " · 30초 연속 확인 중" : ""))
                    if !m.message.isEmpty { Text(m.message).font(.footnote).foregroundStyle(.secondary) }
                    Button("지금 확인") { m.manualCheck() }
                    Button("경보 테스트") { alert.start() }
                    if alert.rearmPending { Text("⏰ 카메라가 아직 풀려 있어 \(Int(CameraAlert.rearmInterval))초 뒤 다시 울려요").font(.footnote).foregroundStyle(.orange) }
                }
                PlacesSection()
                Section {
                    Button("최근 기록 확인하기") { showLogs = true }
                }
            }
            .navigationTitle("카메라 알림")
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
