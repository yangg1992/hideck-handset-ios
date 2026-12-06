import SwiftUI

struct MainView: View {
    @EnvironmentObject var session: AppSession

    var body: some View {
        TabView {
            PhoneTabView()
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

// MARK: - Phone tab (Apple-Phone style): 拨号键盘 / 最近通话 / 通讯录

struct PhoneTabView: View {
    @EnvironmentObject var session: AppSession

    enum Segment: Int { case keypad, recent, contacts }
    @State private var segment: Segment = .keypad

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("", selection: $segment) {
                    Text("拨号键盘").tag(Segment.keypad)
                    Text("最近通话").tag(Segment.recent)
                    Text("通讯录").tag(Segment.contacts)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 14)
                .padding(.top, 4)
                .padding(.bottom, 6)

                switch segment {
                case .keypad: DialpadView()
                case .recent: RecentCallsView()
                case .contacts: ContactsPlaceholderView()
                }
            }
            .navigationTitle("拨号")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
    }
}

// MARK: - Dialpad

struct DialpadView: View {
    @EnvironmentObject var session: AppSession

    @State private var number = ""
    @State private var deviceId = UserDefaults.standard.string(forKey: "device_id") ?? ""
    @State private var showLinePicker = false
    @State private var recording = UserDefaults.standard.bool(forKey: "auto_record")

    private let keys = [["1", ""], ["2", "ABC"], ["3", "DEF"],
                        ["4", "GHI"], ["5", "JKL"], ["6", "MNO"],
                        ["7", "PQRS"], ["8", "TUV"], ["9", "WXYZ"],
                        ["✱", ""], ["0", "+"], ["#", ""]]

    var body: some View {
        VStack(spacing: 8) {
            numberDisplay
            chips
            keypad
            bottomRow
        }
        .padding(.horizontal)
        .onAppear { pickDefaultDevice() }
        .onChange(of: session.devices.count) { _ in pickDefaultDevice() }
        .sheet(isPresented: $showLinePicker) {
            LinePickerSheet(selection: $deviceId)
                .environmentObject(session)
        }
    }

    // MARK: pieces

    private var numberDisplay: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(number.isEmpty ? " " : prettyNumber)
                .font(.system(size: 34, weight: .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, alignment: .center)
            if !number.isEmpty {
                Button {
                    number = String(number.dropLast())
                } label: {
                    Image(systemName: "delete.left")
                        .font(.title3)
                        .foregroundColor(.primary)
                }
                .offset(x: -46)
            }
        }
        .frame(height: 50)
        .padding(.top, 2)
    }

    private var prettyNumber: String {
        // light grouping for CN numbers; leave others as typed
        let d = number.filter { $0.isNumber }
        if d.count == 11 && d.hasPrefix("1") {
            return "\(d.prefix(3)) \(d.dropFirst(3).prefix(4)) \(d.suffix(4))"
        }
        return number
    }

    private var chips: some View {
        HStack(spacing: 10) {
            Button {
                showLinePicker = true
            } label: {
                HStack(spacing: 5) {
                    Circle().fill(Color(red: 0.2, green: 0.78, blue: 0.35)).frame(width: 8, height: 8)
                    Text(lineName)
                        .font(.system(size: 13))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text("▾").font(.system(size: 11)).foregroundColor(.secondary)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color(.secondarySystemBackground)))
            }

            Button {
                recording.toggle()
                UserDefaults.standard.set(recording, forKey: "auto_record")
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: recording ? "record.circle.fill" : "record.circle")
                        .font(.system(size: 13))
                    Text(recording ? "录音 开" : "录音 关")
                        .font(.system(size: 13))
                }
                .foregroundColor(recording ? Color(red: 1, green: 0.23, blue: 0.19) : .secondary)
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color(.secondarySystemBackground)))
            }
        }
    }

    private var lineName: String {
        if deviceId.isEmpty { return "选择线路" }
        if let d = session.devices.first(where: { AppSession.deviceId(of: $0) == deviceId }) {
            return jsonStr(d, "name", "label", "model").nilIfEmpty ?? deviceId
        }
        return deviceId
    }

    private var keypad: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: 3),
                  spacing: 16) {
            ForEach(keys, id: \.[0]) { key in
                Button {
                    if key[0] == "✱" { number.append("*") } else { number.append(key[0]) }
                } label: {
                    VStack(spacing: 1) {
                        Text(key[0]).font(.system(size: 30, weight: .regular))
                        Text(key[1])
                            .font(.system(size: 10, weight: .semibold))
                            .kerning(2)
                            .foregroundColor(.primary)
                            .frame(height: 12)
                    }
                    .frame(width: 74, height: 74)
                    .background(Circle().fill(Color(.secondarySystemBackground)))
                }
                .foregroundColor(.primary)
            }
        }
        .padding(.horizontal, 18)
    }

    private var bottomRow: some View {
        HStack {
            Spacer()
            Button {
                call()
            } label: {
                Image(systemName: "phone.fill")
                    .font(.system(size: 30))
                    .foregroundColor(.white)
                    .frame(width: 74, height: 74)
                    .background(Circle().fill(Color(red: 0.2, green: 0.78, blue: 0.35)))
            }
            Spacer()
        }
        .padding(.bottom, 6)
    }

    // MARK: actions

    private func pickDefaultDevice() {
        if session.devices.contains(where: { AppSession.deviceId(of: $0) == deviceId }) { return }
        guard let first = session.devices.first else { return }
        deviceId = AppSession.deviceId(of: first)
    }

    private func call() {
        guard !number.isEmpty else { return }
        guard !deviceId.isEmpty else {
            session.lastError = "请先选择线路（无可用设备）"
            return
        }
        UserDefaults.standard.set(deviceId, forKey: "device_id")
        session.callManager.makeCall(deviceId: deviceId, callee: number)
    }
}

// MARK: - Recent calls (dialer segment)

struct RecentCallsView: View {
    @EnvironmentObject var session: AppSession

    @State private var records: [CallInfo] = []

    var body: some View {
        List {
            ForEach(records.prefix(30)) { call in
                HStack(spacing: 10) {
                    Image(systemName: call.isInbound ? "arrow.down.left" : "arrow.up.right")
                        .foregroundColor(call.isInbound ? (call.status == "missed" ? .red : .green) : .blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(call.peer.isEmpty ? "未知号码" : call.peer)
                        Text(subtitle(call)).font(.caption).foregroundColor(.secondary)
                    }
                    Spacer()
                    Text(call.statusLabel).font(.caption).foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !call.peer.isEmpty, session.callManager.state == .idle else { return }
                    let dev = call.deviceId.isEmpty
                        ? (UserDefaults.standard.string(forKey: "device_id") ?? "")
                        : call.deviceId
                    session.callManager.makeCall(deviceId: dev, callee: call.peer)
                }
            }
            if records.isEmpty {
                Text("暂无通话记录").foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .listStyle(.plain)
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .phoneHistoryChanged)) { _ in
            Task { await load() }
        }
    }

    private func subtitle(_ c: CallInfo) -> String {
        let dev = session.deviceName(for: c.deviceId)
        let ts = c.startedAt.replacingOccurrences(of: "T", with: " ").prefix(16)
        return [dev.isEmpty ? nil : dev, ts.isEmpty ? nil : String(ts)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func load() async {
        guard let api = session.api else { return }
        do {
            records = try await api.phoneHistory(limit: 50).map { CallInfo.from($0) }
        } catch {}
    }
}

struct ContactsPlaceholderView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.crop.circle").font(.system(size: 44)).foregroundColor(.secondary)
            Text("通讯录同步暂未开放").foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
