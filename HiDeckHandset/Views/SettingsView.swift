import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var session: AppSession

    var body: some View {
        NavigationView {
            List {
                Section("服务器") {
                    HStack {
                        Text("地址")
                        Spacer()
                        Text(session.server).foregroundColor(.secondary)
                    }
                    Button("重新加载设备") { Task { await session.loadDevices() } }
                }

                Section {
                    NavigationLink {
                        RecordingsView().environmentObject(session)
                    } label: {
                        Label("通话录音", systemImage: "waveform")
                    }
                }

                Section("设备（\(session.devices.count)）") {
                    if session.devices.isEmpty {
                        Text("未找到电话设备").foregroundColor(.secondary)
                    }
                    ForEach(Array(session.devices.enumerated()), id: \.offset) { _, d in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(jsonStr(d, "name", "label", "model").nilIfEmpty ?? "未命名")
                            Text(subtitle(d)).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }

                Section {
                    Button("退出登录", role: .destructive) { session.logout() }
                }

                Section {
                    Text("HiDeck Handset for iOS v1.0 · TrollStore 版")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
        }
        .navigationViewStyle(.stack)
    }

    private func subtitle(_ d: JSON) -> String {
        [AppSession.deviceId(of: d),
         jsonStr(d, "iccid", "imei").nilIfEmpty,
         jsonStr(d, "interface").nilIfEmpty.map { "接口 " + $0 }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}
