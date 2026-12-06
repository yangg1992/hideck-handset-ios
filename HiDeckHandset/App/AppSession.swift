import Foundation
import Network
import SwiftUI

/// App-wide session: login state, device cache, SSE events, SMS badge, call manager.
@MainActor
final class AppSession: ObservableObject {
    static let shared = AppSession()

    @Published var api: ApiClient?
    @Published var server = ""
    @Published var devices: [JSON] = []
    @Published var smsUnread = 0
    @Published var lastError: String?

    let callManager: CallManager

    private var events: PhoneEventsStream?
    private var smsPollTask: Task<Void, Never>?
    private var lastSmsId: Int {
        get { UserDefaults.standard.integer(forKey: "last_sms_id") }
        set { UserDefaults.standard.set(newValue, forKey: "last_sms_id") }
    }

    private init() {
        callManager = CallManager(apiProvider: { AppSession.shared.api })
    }

    var isLoggedIn: Bool { api != nil }

    // ---------------------------------------------------------------- login

    /// Restore a stored session (token in Keychain) if present.
    func bootstrap() {
        guard api == nil,
              let storedServer = UserDefaults.standard.string(forKey: "server"), !storedServer.isEmpty,
              let token = Keychain.get("token"), !token.isEmpty else { return }
        server = storedServer
        api = ApiClient(base: storedServer, token: token)
        onLoggedIn()
    }

    func login(server raw: String, username: String, password: String, remember: Bool) async throws {
        let base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = try await ApiClient.login(base: base, username: username, password: password)
        server = base
        api = ApiClient(base: base, token: token)
        Keychain.set(token, for: "token")
        UserDefaults.standard.set(base, forKey: "server")
        UserDefaults.standard.set(username, forKey: "username")
        if remember {
            UserDefaults.standard.set(username, forKey: "saved_user")
            Keychain.set(password, for: "password")
        } else {
            UserDefaults.standard.set("", forKey: "saved_user")
            Keychain.delete("password")
        }
        onLoggedIn()
    }

    func logout() {
        events?.stop()
        smsPollTask?.cancel()
        callManager.shutdown()
        api = nil
        devices = []
        smsUnread = 0
        Keychain.delete("token")
    }

    private func onLoggedIn() {
        Task { await loadDevices() }
        startEvents()
        startSmsPolling()
    }

    // ------------------------------------------------------------- devices

    func loadDevices() async {
        guard let api else { return }
        do {
            devices = try await api.phoneDevices()
        } catch let e as ApiError {
            if e.code == 401 { logout() } else { lastError = e.message }
        } catch {
            lastError = "加载设备失败：\(error.localizedDescription)"
        }
    }

    static func deviceId(of o: JSON) -> String { jsonStr(o, "device_id", "id") }

    func deviceLabel(_ o: JSON) -> String {
        let name = jsonStr(o, "name", "label", "model", "product", "iccid", "imei")
        return "\(name)（\(Self.deviceId(of: o))）"
    }

    func deviceName(for id: String) -> String {
        guard !id.isEmpty else { return "" }
        if let d = devices.first(where: { Self.deviceId(of: $0) == id }) {
            return jsonStr(d, "name", "label", "model").nilIfEmpty ?? id
        }
        return id
    }

    // -------------------------------------------------------------- events

    private func startEvents() {
        guard let api else { return }
        events?.stop()
        let stream = PhoneEventsStream()
        events = stream
        stream.start(base: api.base, token: api.token) { [weak self] json, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.callManager.onPhoneEvent(json)
                let type = jsonStr(json, "type")
                if type.contains("call") {
                    // keep history lists fresh when the app is in front
                    NotificationCenter.default.post(name: .phoneHistoryChanged, object: nil)
                }
            }
        }
    }

    // --------------------------------------------------------- sms badge

    private func startSmsPolling() {
        smsPollTask?.cancel()
        smsPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let api = self.api else { return }
                do {
                    let resp = try await api.smsNotifications(afterId: self.lastSmsId)
                    let items: [JSON] = ["notifications", "items", "messages", "data", "list", "results"]
                        .lazy.compactMap { resp[$0] as? [JSON] }.first ?? (resp["id"] != nil ? [resp] : [])
                    var maxId = self.lastSmsId
                    var fresh = 0
                    for o in items {
                        let id = jsonInt(o, "id", default: -1)
                        if id > maxId { maxId = id; fresh += 1 }
                    }
                    if maxId > self.lastSmsId { self.lastSmsId = maxId }
                    if fresh > 0 {
                        await MainActor.run { self.smsUnread += fresh }
                    }
                } catch {
                    // ignore transient poll errors
                }
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    func clearSmsBadge() { smsUnread = 0 }

    // ---------------------------------------------------------- reachability

    /// Quick TCP connect probe (like the Android login screen).
    static func probeServer(_ raw: String, timeout: TimeInterval = 1.5) async -> Bool {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host else { return false }
        let portInt = url.port ?? (url.scheme == "https" ? 443 : 80)
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: portInt)) else { return false }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let done = OnceFlag()
            conn.stateUpdateHandler = { (state: NWConnection.State) in
                switch state {
                case .ready:
                    if done.fire() { conn.cancel(); cont.resume(returning: true) }
                case .failed, .cancelled:
                    if done.fire() { conn.cancel(); cont.resume(returning: false) }
                default:
                    break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if done.fire() { conn.cancel(); cont.resume(returning: false) }
            }
        }
    }
}

extension Notification.Name {
    static let phoneHistoryChanged = Notification.Name("hideck.phoneHistoryChanged")
    static let smsChanged = Notification.Name("hideck.smsChanged")
}

/// Fire-exactly-once helper for continuation-safe callbacks.
final class OnceFlag: @unchecked Sendable {
    private var fired = false
    private let lock = NSLock()
    func fire() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}
