import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var session: AppSession

    @State private var records: [CallInfo] = []
    @State private var loading = false
    @State private var filterDevice = ""
    @State private var showPicker = false

    var body: some View {
        NavigationView {
            List {
                LinePickerRow(label: "线路", selection: $filterDevice,
                              placeholder: "全部卡", isPresented: $showPicker)
                    .listRowBackground(Color(.secondarySystemGroupedBackground))

                ForEach(filtered) { call in
                    HStack(spacing: 12) {
                        Image(systemName: iconName(call))
                            .foregroundColor(call.isInbound ? (call.status == "missed" ? .red : .green) : .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(call.peer.isEmpty ? "未知号码" : call.peer).font(.body)
                            Text(subtitle(call)).font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(call.statusLabel).font(.caption).foregroundColor(.secondary)
                            if call.hasRecording {
                                Label("录音", systemImage: "waveform")
                                    .font(.caption2).labelStyle(.titleAndIcon)
                                    .foregroundColor(.red)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard !call.peer.isEmpty, session.callManager.state == .idle else { return }
                        session.callManager.makeCall(
                            deviceId: call.deviceId.isEmpty ? preferredDevice() : call.deviceId,
                            callee: call.peer)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("通话记录")
            .refreshable { await load() }
            .task { await load() }
            .onReceive(NotificationCenter.default.publisher(for: .phoneHistoryChanged)) { _ in
                Task { await load() }
            }
            .sheet(isPresented: $showPicker) {
                LinePickerSheet(selection: $filterDevice, allowsAll: true)
                    .environmentObject(session)
            }
        }
        .navigationViewStyle(.stack)
    }

    private var filtered: [CallInfo] {
        filterDevice.isEmpty ? records : records.filter { $0.deviceId == filterDevice }
    }

    private func iconName(_ c: CallInfo) -> String {
        c.isInbound ? "phone.arrow.down.left" : "phone.arrow.up.right"
    }

    private func subtitle(_ c: CallInfo) -> String {
        let dev = session.deviceName(for: c.deviceId)
        let ts = c.startedAt.replacingOccurrences(of: "T", with: " ").prefix(16)
        return [dev.isEmpty ? nil : dev, ts.isEmpty ? nil : String(ts)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func preferredDevice() -> String {
        UserDefaults.standard.string(forKey: "device_id")
            ?? session.devices.first.map { AppSession.deviceId(of: $0) } ?? ""
    }

    private func load() async {
        guard let api = session.api, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let arr = try await api.phoneHistory(limit: 100)
            records = arr.map { CallInfo.from($0) }
        } catch {
            // keep the previous list
        }
    }
}
