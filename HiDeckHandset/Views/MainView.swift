import SwiftUI

struct MainView: View {
    @EnvironmentObject var session: AppSession

    var body: some View {
        TabView {
            DialerView()
                .tabItem { Label("拨号", systemImage: "number") }
            HistoryView()
                .tabItem { Label("记录", systemImage: "clock.arrow.circlepath") }
            SMSListView()
                .tabItem { Label("短信", systemImage: "message") }
                .badge(session.smsUnread)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .onAppear { Task { await session.loadDevices() } }
    }
}

// MARK: - Dialer

struct DialerView: View {
    @EnvironmentObject var session: AppSession

    @State private var number = ""
    @State private var deviceId = UserDefaults.standard.string(forKey: "device_id") ?? ""

    private let keys = [["1", ""], ["2", "ABC"], ["3", "DEF"],
                        ["4", "GHI"], ["5", "JKL"], ["6", "MNO"],
                        ["7", "PQRS"], ["8", "TUV"], ["9", "WXYZ"],
                        ["*", ""], ["0", "+"], ["#", ""]]

    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                devicePicker
                numberDisplay
                keypad
                bottomRow
            }
            .padding(.horizontal)
            .navigationTitle("拨号")
            .onAppear { pickDefaultDevice() }
            .onChange(of: session.devices.count) { _ in pickDefaultDevice() }
        }
        .navigationViewStyle(.stack)
    }

    private var devicePicker: some View {
        Picker("线路", selection: $deviceId) {
            if session.devices.isEmpty {
                Text("未找到电话设备").tag(deviceId)
            }
            ForEach(Array(session.devices.enumerated()), id: \.offset) { _, d in
                Text(session.deviceLabel(d)).tag(AppSession.deviceId(of: d))
            }
        }
        .pickerStyle(.menu)
        .onChange(of: deviceId) { v in UserDefaults.standard.set(v, forKey: "device_id") }
    }

    private var numberDisplay: some View {
        Text(number.isEmpty ? " " : number)
            .font(.system(size: 36, weight: .medium, design: .monospaced))
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 54)
            .padding(.top, 4)
    }

    private var keypad: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
            ForEach(keys, id: \.[0]) { key in
                Button {
                    number.append(key[0])
                } label: {
                    VStack(spacing: 2) {
                        Text(key[0]).font(.system(size: 30))
                        Text(key[1]).font(.system(size: 10)).kerning(2)
                            .foregroundColor(.secondary)
                            .frame(height: 12)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 72)
                    .background(Circle().fill(Color(.secondarySystemBackground)))
                }
                .foregroundColor(.primary)
            }
        }
        .padding(.horizontal, 12)
    }

    private var bottomRow: some View {
        HStack {
            Button {
                number = String(number.dropLast())
            } label: {
                Image(systemName: "delete.left").font(.title2)
            }
            Spacer()
            Button {
                call()
            } label: {
                Image(systemName: "phone.fill")
                    .font(.title)
                    .foregroundColor(.white)
                    .frame(width: 68, height: 68)
                    .background(Circle().fill(Color.green))
            }
            Spacer()
            Button("清空") { number = "" }
        }
        .padding(.bottom, 8)
    }

    private func pickDefaultDevice() {
        if session.devices.contains(where: { AppSession.deviceId(of: $0) == deviceId }) { return }
        if let first = session.devices.first {
            deviceId = AppSession.deviceId(of: first)
        }
    }

    private func call() {
        guard !number.isEmpty else { return }
        guard !deviceId.isEmpty else {
            session.lastError = "请先选择线路（无可用设备）"
            return
        }
        session.callManager.makeCall(deviceId: deviceId, callee: number)
    }
}
