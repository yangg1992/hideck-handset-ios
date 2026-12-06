import SwiftUI

struct SMSListView: View {
    @EnvironmentObject var session: AppSession

    @State private var threads: [JSON] = []
    @State private var filterDevice = ""
    @State private var showNew = false
    @State private var showPicker = false

    var body: some View {
        NavigationView {
            List {
                LinePickerRow(label: "线路", selection: $filterDevice,
                              placeholder: "全部卡", isPresented: $showPicker)
                    .listRowBackground(Color(.secondarySystemGroupedBackground))

                ForEach(Array(filtered.enumerated()), id: \.offset) { _, t in
                    NavigationLink {
                        SMSThreadView(thread: t)
                    } label: {
                        threadRow(t)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("短信")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showNew = true } label: { Image(systemName: "square.and.pencil") }
                }
            }
            .sheet(isPresented: $showNew) { NewSMSView() }
            .sheet(isPresented: $showPicker) {
                LinePickerSheet(selection: $filterDevice, allowsAll: true)
                    .environmentObject(session)
            }
            .refreshable { await load() }
            .task { await load() }
            .onAppear { session.clearSmsBadge() }
            .onReceive(NotificationCenter.default.publisher(for: .smsChanged)) { _ in
                Task { await load() }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var filtered: [JSON] {
        filterDevice.isEmpty ? threads : threads.filter { jsonStr($0, "device_id") == filterDevice }
    }

    private func threadRow(_ t: JSON) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(jsonStr(t, "peer", "phone").nilIfEmpty ?? "?").font(.body).bold()
                Spacer()
                Text(String(jsonStr(t, "last_timestamp").prefix(16)).replacingOccurrences(of: "T", with: " "))
                    .font(.caption2).foregroundColor(.secondary)
                if jsonInt(t, "unread_count") > 0 {
                    Text("\(jsonInt(t, "unread_count"))")
                        .font(.caption2).bold().foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.red))
                }
            }
            Text(jsonStr(t, "last_content").replacingOccurrences(of: "\n", with: " "))
                .font(.caption).foregroundColor(.secondary).lineLimit(1)
            let dev = jsonStr(t, "device_name").nilIfEmpty ?? session.deviceName(for: jsonStr(t, "device_id"))
            if !dev.isEmpty {
                Text(dev).font(.caption2).foregroundColor(.secondary)
            }
        }
    }

    private func load() async {
        guard let api = session.api else { return }
        do {
            threads = try await api.smsThreads()
        } catch {
            // keep the previous list
        }
    }
}

// MARK: - Thread

struct SMSThreadView: View {
    let thread: JSON
    @EnvironmentObject var session: AppSession

    @State private var messages: [JSON] = []
    @State private var draft = ""
    @State private var sending = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(Array(messages.enumerated()), id: \.offset) { idx, m in
                            bubble(m).id(idx)
                        }
                    }
                    .padding(10)
                }
                .onChange(of: messages.count) { n in
                    if n > 0 { withAnimation { proxy.scrollTo(n - 1, anchor: .bottom) } }
                }
            }
            Divider()
            HStack {
                TextField("输入短信…", text: $draft)
                    .textFieldStyle(.roundedBorder)
                Button {
                    send()
                } label: {
                    if sending { ProgressView() } else { Image(systemName: "paperplane.fill") }
                }
                .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(10)
        }
        .navigationTitle(jsonStr(thread, "peer", "phone").nilIfEmpty ?? "?")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func bubble(_ m: JSON) -> some View {
        let text = jsonStr(m, "message", "body", "text", "content")
        let typeInt = jsonInt(m, "type")
        let dir = jsonStr(m, "direction", "box").lowercased()
        let outgoing = typeInt == 2 || dir.contains("out") || dir.contains("send")
        let ts = Self.timestamp(m)
        return VStack(alignment: outgoing ? .trailing : .leading, spacing: 2) {
            Text(text)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10)
                    .fill(outgoing ? Color.blue.opacity(0.15) : Color(.secondarySystemBackground)))
            if !ts.isEmpty {
                Text(ts).font(.caption2).foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
    }

    private static func timestamp(_ m: JSON) -> String {
        guard let d = dateOf(m) else {
            for k in ["timestamp", "time", "created_at", "date"] {
                if let s = m[k] as? String, !s.isEmpty {
                    return String(s.replacingOccurrences(of: "T", with: " ").prefix(16))
                }
            }
            return ""
        }
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f.string(from: d)   // rendered in the phone's local time zone
    }

    /// First parseable date among the usual timestamp keys (handles mixed
    /// UTC offsets like +08:00/+08:00 and nanosecond fractions, like Android).
    /// `created_at` (server receive/store time) comes FIRST: carrier replies
    /// carry a timestamp (SCT) that can predate the message that triggered
    /// them, so only created_at orders a conversation correctly.
    static func dateOf(_ m: JSON) -> Date? {
        for k in ["created_at", "timestamp", "time", "date"] {
            if let s = m[k] as? String, !s.isEmpty {
                if let d = parseRFC3339(s) { return d }
                if let n = Double(s), n != 0 {
                    return Date(timeIntervalSince1970: n < 1_000_000_000_000 ? n / 1000 : n)
                }
            }
            if let n = m[k] as? NSNumber, n.doubleValue != 0 {
                return Date(timeIntervalSince1970: n.doubleValue < 1_000_000_000_000 ? n.doubleValue / 1000 : n.doubleValue)
            }
        }
        return nil
    }

    /// Strict RFC3339 parse: any-length fractional seconds are truncated to
    /// milliseconds; offsets may be Z, ±hh:mm (mixed zones in one thread!).
    static func parseRFC3339(_ raw: String) -> Date? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if let r = s.range(of: "\\.\\d+", options: .regularExpression) {
            let digits = s[r].dropFirst(1)
            let keep = digits.prefix(3)
            s = s.replacingCharacters(in: r, with: "." + keep)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = s.contains(".") ? "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX" : "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        if let d = f.date(from: s) { return d }
        // tolerate a space instead of 'T'
        f.dateFormat = f.dateFormat.replacingOccurrences(of: "'T'", with: " ")
        return f.date(from: s)
    }

    private func load() async {
        guard let api = session.api else { return }
        let peer = jsonStr(thread, "peer", "phone")
        do {
            let arr = try await api.smsMessages(
                peer: peer,
                deviceId: jsonStr(thread, "device_id").nilIfEmpty,
                iccid: jsonStr(thread, "iccid").nilIfEmpty,
                imsi: jsonStr(thread, "imsi").nilIfEmpty)
            messages = arr.sorted { a, b in
                let (ta, tb) = (Self.epochMs(a), Self.epochMs(b))
                if ta != tb { return ta < tb }
                // same second: order by server-side creation time
                return Self.createdMs(a) < Self.createdMs(b)
            }
        } catch {
            // ignore
        }
    }

    private static func epochMs(_ m: JSON) -> Double {
        dateOf(m)?.timeIntervalSince1970 ?? -1
    }

    private static func createdMs(_ m: JSON) -> Double {
        guard let s = m["created_at"] as? String, let d = parseRFC3339(s) else { return -1 }
        return d.timeIntervalSince1970
    }

    private func send() {
        guard let api = session.api else { return }
        let deviceId = jsonStr(thread, "device_id").nilIfEmpty
            ?? UserDefaults.standard.string(forKey: "device_id").flatMap { $0.isEmpty ? nil : $0 }
            ?? ""
        guard !deviceId.isEmpty else {
            session.lastError = "该会话缺少线路信息，无法发送"
            return
        }
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                _ = try await api.smsSend(deviceId: deviceId,
                                          phone: jsonStr(thread, "peer", "phone"),
                                          message: body)
                draft = ""
                await load()
            } catch let e as ApiError {
                session.lastError = "发送失败：\(e.message)"
            } catch {
                session.lastError = "发送失败"
            }
        }
    }
}

// MARK: - New SMS

struct NewSMSView: View {
    @EnvironmentObject var session: AppSession
    @Environment(\.dismiss) private var dismiss

    @State private var deviceId = UserDefaults.standard.string(forKey: "device_id") ?? ""
    @State private var phone = ""
    @State private var message = ""
    @State private var sending = false
    @State private var showPicker = false

    var body: some View {
        NavigationView {
            Form {
                LinePickerRow(label: "线路", selection: $deviceId,
                              placeholder: "选择线路", isPresented: $showPicker)
                TextField("号码", text: $phone)
                    .keyboardType(.phonePad)
                TextField("短信内容", text: $message)
                Button {
                    send()
                } label: {
                    HStack {
                        Spacer()
                        if sending { ProgressView() } else { Text("发 送").bold() }
                        Spacer()
                    }
                }
                .disabled(sending || phone.isEmpty || message.isEmpty)
            }
            .navigationTitle("新建短信")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $showPicker) {
                LinePickerSheet(selection: $deviceId)
                    .environmentObject(session)
            }
            .onAppear {
                if deviceId.isEmpty, let first = session.devices.first {
                    deviceId = AppSession.deviceId(of: first)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func send() {
        guard let api = session.api else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                _ = try await api.smsSend(deviceId: deviceId, phone: phone, message: message)
                await MainActor.run {
                    NotificationCenter.default.post(name: .smsChanged, object: nil)
                    dismiss()
                }
            } catch let e as ApiError {
                session.lastError = "发送失败：\(e.message)"
            } catch {
                session.lastError = "发送失败"
            }
        }
    }
}
