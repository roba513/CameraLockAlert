import SwiftUI

struct WatchContentView: View {
    @EnvironmentObject var s: WatchSession
    var body: some View {
        NavigationStack {
            if s.localAlarm || s.sirenOn {
                alarmView
            } else {
                mainView
            }
        }
    }

    var mainView: some View {
        List {
            Section {
                row("위치", s.locationText)
                row("카메라", s.cameraText)
                row("마지막 확인", s.lastCheckText)
                row("경보", s.sirenOn ? "울리는 중" : "꺼짐")
                if !s.reachable {
                    Text("아이폰 연결 안 됨").font(.footnote).foregroundStyle(.orange)
                }
            }
            Section {
                Button("지금 확인") { s.check() }
                Button("경보 테스트") { s.testAlarm() }.tint(.red)
                Button("경보 끄기") { s.stopAlarm() }
            }
            if !s.info.isEmpty {
                Text(s.info).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("카메라 알림")
    }

    var alarmView: some View {
        ZStack {
            Color.red.ignoresSafeArea()
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.title).foregroundStyle(.white)
                Text("카메라 잠금이 풀려 있어요").font(.headline).foregroundStyle(.white).multilineTextAlignment(.center)
                Button("경보 끄기") { s.stopAlarm() }
                    .buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.red)
            }.padding()
        }
    }

    func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).font(.footnote); Spacer(); Text(v).font(.footnote).foregroundStyle(.secondary) }
    }
}
