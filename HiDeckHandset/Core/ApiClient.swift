import Foundation

// MARK: - JSON helpers (server responses are parsed defensively, like the Android client)

typealias JSON = [String: Any]

/// First non-empty string value among the given keys.
func jsonStr(_ o: JSON, _ keys: String...) -> String {
    for k in keys {
        if let v = o[k] as? String, !v.isEmpty { return v }
        if let n = o[k] as? NSNumber { return n.stringValue }
    }
    return ""
}

func jsonBool(_ o: JSON, _ key: String, default: Bool = false) -> Bool {
    if let b = o[key] as? Bool { return b }
    if let n = o[key] as? NSNumber { return n.boolValue }
    return `default`
}

func jsonInt(_ o: JSON, _ key: String, default: Int = 0) -> Int {
    if let n = o[key] as? NSNumber { return n.intValue }
    if let s = o[key] as? String, let n = Int(s) { return n }
    return `default`
}

/// Decode a payload that may be a bare JSON array or an object wrapping one.
func jsonArray(_ data: Data, wrapperKeys: [String]) -> [JSON] {
    if let arr = try? JSONSerialization.jsonObject(with: data) as? [JSON] { return arr }
    if let obj = try? JSONSerialization.jsonObject(with: data) as? JSON {
        for k in wrapperKeys {
            if let arr = obj[k] as? [JSON] { return arr }
        }
    }
    return []
}

// MARK: - Errors

struct ApiError: Error, LocalizedError {
    let code: Int
    let message: String
    var errorDescription: String? { message }
}

// MARK: - ApiClient

/// Thin async REST client for HiDeck (`http://host:7575`).
/// All endpoints live under /api and use `Authorization: Bearer <token>`.
/// Phone/SMS control calls additionally carry the `X-Phone-Lease` header when a media lease is held.
final class ApiClient {
    let base: String   // trimmed, no trailing slash
    let token: String

    init(base: String, token: String) {
        self.base = base.hasSuffix("/") ? String(base.dropLast()) : base
        self.token = token
    }

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    // ---------- auth ----------

    static func login(base raw: String, username: String, password: String) async throws -> String {
        let base = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        guard let url = URL(string: base + "/api/auth/login") else {
            throw ApiError(code: -1, message: "服务器地址无效")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["username": username, "password": password])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw ApiError(code: -1, message: "无响应") }
        let obj = (try? JSONSerialization.jsonObject(with: data) as? JSON) ?? [:]
        guard (200..<300).contains(http.statusCode) else {
            throw ApiError(code: http.statusCode, message: Self.parseMsg(obj, data, fallback: "登录失败"))
        }
        guard let token = obj["token"] as? String, !token.isEmpty else {
            throw ApiError(code: -1, message: "响应缺少 token")
        }
        return token
    }

    private static func parseMsg(_ obj: JSON, _ data: Data, fallback: String) -> String {
        if let m = obj["message"] as? String, !m.isEmpty { return m }
        return String(data: data, encoding: .utf8).flatMap { $0.isEmpty ? nil : String($0.prefix(120)) } ?? fallback
    }

    // ---------- plumbing ----------

    @discardableResult
    private func request(_ method: String, _ path: String, body: JSON? = nil, lease: String? = nil) async throws -> Data {
        guard let url = URL(string: base + "/api" + path) else {
            throw ApiError(code: -1, message: "URL 无效: \(path)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let lease, !lease.isEmpty { req.setValue(lease, forHTTPHeaderField: "X-Phone-Lease") }
        if let body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw ApiError(code: -1, message: "无响应") }
            if http.statusCode == 401 { throw ApiError(code: 401, message: "会话失效，请重新登录") }
            guard (200..<300).contains(http.statusCode) else {
                let obj = (try? JSONSerialization.jsonObject(with: data) as? JSON) ?? [:]
                throw ApiError(code: http.statusCode, message: Self.parseMsg(obj, data, fallback: "HTTP \(http.statusCode)"))
            }
            return data
        } catch let e as ApiError {
            throw e
        } catch {
            throw ApiError(code: -1, message: error.localizedDescription)
        }
    }

    private func json(_ method: String, _ path: String, body: JSON? = nil, lease: String? = nil) async throws -> JSON {
        let data = try await request(method, path, body: body, lease: lease)
        if data.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? JSON) ?? [:]
    }

    // ---------- phone ----------

    func phoneDevices() async throws -> [JSON] {
        try await jsonArray(request("GET", "/phone/devices"), wrapperKeys: ["devices"])
    }

    func phoneHistory(limit: Int = 100) async throws -> [JSON] {
        try await jsonArray(request("GET", "/phone/history?limit=\(limit)"), wrapperKeys: ["records"])
    }

    func phoneActiveCalls() async throws -> [JSON] {
        try await jsonArray(request("GET", "/phone/calls/active"), wrapperKeys: ["calls"])
    }

    struct MediaSession {
        let mediaId: String
        let lease: String?
        let sdp: String
    }

    /// POST /phone/media {sdp} -> {media_id, lease, answer sdp}
    func createMedia(offerSdp: String) async throws -> MediaSession {
        let o = try await json("POST", "/phone/media", body: ["sdp": offerSdp])
        let answer = ["sdp", "answer", "remote_sdp", "answer_sdp", "sdp_answer"]
            .compactMap { o[$0] as? String }
            .first { $0.contains("m=audio") || $0.contains("v=") }
        guard let sdp = answer else { throw ApiError(code: -1, message: "media 响应缺少 answer SDP") }
        return MediaSession(
            mediaId: jsonStr(o, "media_id", "mediaId"),
            lease: jsonStr(o, "lease", "media_lease").nilIfEmpty,
            sdp: sdp
        )
    }

    func releaseMedia(mediaId: String, lease: String?) async {
        let encoded = mediaId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? mediaId
        _ = try? await request("DELETE", "/phone/media/\(encoded)", lease: lease)
    }

    func startCall(deviceId: String, callee: String, mediaId: String, lease: String?, record: Bool = false) async throws -> JSON {
        var body: JSON = ["device_id": deviceId, "callee": callee, "media_id": mediaId]
        if record { body["record"] = true }
        return try await json("POST", "/phone/calls", body: body, lease: lease)
    }

    func answerCall(callId: String, mediaId: String, lease: String?) async throws -> JSON {
        try await json("POST", "/phone/calls/\(Self.enc(callId))/answer", body: ["media_id": mediaId], lease: lease)
    }

    func rejectCall(callId: String, lease: String?) async throws {
        _ = try await json("POST", "/phone/calls/\(Self.enc(callId))/reject", body: [:], lease: lease)
    }

    func hangupCall(callId: String, lease: String?) async throws {
        _ = try await request("DELETE", "/phone/calls/\(Self.enc(callId))", lease: lease)
    }

    func dtmf(callId: String, digit: String, lease: String?) async throws {
        _ = try await json("POST", "/phone/calls/\(Self.enc(callId))/dtmf", body: ["digit": digit], lease: lease)
    }

    func holdCall(callId: String, lease: String?) async throws {
        _ = try await json("POST", "/phone/calls/\(Self.enc(callId))/hold", body: [:], lease: lease)
    }

    func resumeCall(callId: String, lease: String?) async throws {
        _ = try await json("POST", "/phone/calls/\(Self.enc(callId))/resume", body: [:], lease: lease)
    }

    // ---------- sms ----------

    func smsThreads() async throws -> [JSON] {
        try await jsonArray(request("GET", "/sms/contacts"), wrapperKeys: ["contacts"])
    }

    /// Query rules: peer + exactly one of device_id/imsi/iccid.
    func smsMessages(peer: String, deviceId: String?, iccid: String?, imsi: String?, limit: Int = 100) async throws -> [JSON] {
        var p: [String: String] = ["peer": peer, "limit": String(limit)]
        if let iccid, !iccid.isEmpty { p["iccid"] = iccid }
        else if let imsi, !imsi.isEmpty { p["imsi"] = imsi }
        else if let deviceId, !deviceId.isEmpty { p["device_id"] = deviceId }
        let q = p.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")" }
            .joined(separator: "&")
        return try await jsonArray(request("GET", "/sms/thread?\(q)"), wrapperKeys: ["messages", "items", "data"])
    }

    func smsSend(deviceId: String, phone: String, message: String) async throws -> JSON {
        try await json("POST", "/sms/send", body: ["device_id": deviceId, "phone": phone, "message": message])
    }

    func smsNotifications(afterId: Int) async throws -> JSON {
        try await json("GET", "/sms/notifications" + (afterId > 0 ? "?after_id=\(afterId)" : ""))
    }

    // ---------- call recordings (server-side files) ----------

    /// Streaming URL for a server recording (requires Authorization header;
    /// pass `authHeaderOptions` to AVURLAsset).
    func recordingURL(name: String) -> URL? {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        return URL(string: base + "/api/phone/recordings/" + encoded)
    }

    var authHeaderOptions: [String: Any] {
        ["AVURLAssetHTTPHeaderFieldsKey": ["Authorization": "Bearer \(token)"]]
    }

    /// Download a recording to a temporary file (for playback/share outside AVPlayer).
    func downloadRecording(name: String) async throws -> URL {
        guard let url = recordingURL(name: name) else { throw ApiError(code: -1, message: "录音地址无效") }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ApiError(code: -1, message: "录音下载失败")
        }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(name.replacingOccurrences(of: "/", with: "_"))
        try data.write(to: tmp)
        return tmp
    }

    func phoneLookup(phone: String) async throws -> JSON {
        let q = phone.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return try await json("GET", "/phone/lookup?number=\(q)")
    }

    private static func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
