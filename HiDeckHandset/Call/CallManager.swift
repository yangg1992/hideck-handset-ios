import Foundation
import AVFoundation
import WebRTC

/// VoWiFi call state machine, mirroring the Android CallManager:
/// WebRTC (PCMU only, non-trickle host-candidate SDP) + HiDeck REST signaling
/// (POST /phone/media -> /phone/calls, X-Phone-Lease header).
@MainActor
final class CallManager: NSObject, ObservableObject {

    enum State: String { case idle, outgoing, ringing, connecting, connected }

    @Published private(set) var state: State = .idle
    @Published private(set) var current: CallInfo?
    @Published private(set) var muted = false
    @Published private(set) var speakerOn = false
    @Published private(set) var connectedAt: Date?
    /// One-shot error message for the UI (alert).
    @Published var lastError: String?

    private let apiProvider: () -> ApiClient?
    init(apiProvider: @escaping () -> ApiClient?) {
        self.apiProvider = apiProvider
    }

    // WebRTC objects (created and used on the main thread only).
    private var factory: RTCPeerConnectionFactory?
    private var audioSource: RTCAudioSource?
    private var audioTrack: RTCAudioTrack?
    private var peerConnection: RTCPeerConnection?
    private var transceiver: RTCRtpTransceiver?

    private var mediaId = ""
    private var lease: String?

    // Active-call sync (so a remote hangup is noticed even without SSE events).
    private var pollTask: Task<Void, Never>?
    private var seenActive = false
    private var callStartedAt = Date.distantPast
    /// Incremented on every teardown; async call setup aborts when it notices a mismatch.
    private var callGeneration = 0

    var isBusy: Bool { state != .idle }

    /// Global call-recording preference (server-side recording, sent with startCall).
    var recordEnabled: Bool { UserDefaults.standard.bool(forKey: "auto_record") }

    // ------------------------------------------------------------------ API

    func makeCall(deviceId: String, callee: String) {
        guard state == .idle else { lastError = "已有进行中的通话"; return }
        current = CallInfo(callId: "", peer: callee, direction: "outbound", status: "calling", deviceId: deviceId)
        seenActive = false
        callStartedAt = Date()
        state = .outgoing
        let gen = callGeneration
        Task {
            do {
                let api = try requireApi()
                let (mid, ls) = try await createMediaAndConnect(gen: gen)
                guard gen == callGeneration else {
                    await api.releaseMedia(mediaId: mid, lease: ls)
                    return
                }
                mediaId = mid; lease = ls
                let json = try await api.startCall(deviceId: deviceId, callee: callee,
                                                   mediaId: mid, lease: ls, record: recordEnabled)
                guard gen == callGeneration else {
                    try? await api.hangupCall(callId: jsonStr(json, "call_id"), lease: ls)
                    await api.releaseMedia(mediaId: mid, lease: ls)
                    return
                }
                var call = CallInfo.from(json)
                if call.callId.isEmpty { call = current ?? call }
                call.mediaId = mid
                current = call
                startPolling()
            } catch {
                guard gen == callGeneration else { return }  // user already hung up
                fail(error, prefix: "发起通话失败")
            }
        }
    }

    /// Feed an event from the /api/phone/events SSE stream.
    func onPhoneEvent(_ json: JSON) {
        guard let callObj = json["call"] as? JSON else { return }
        let call = CallInfo.from(callObj)
        guard !call.callId.isEmpty else { return }
        let type = jsonStr(json, "type")

        if var cur = current, cur.callId == call.callId {
            cur.peer = call.peer.isEmpty ? cur.peer : call.peer
            cur.status = call.status
            cur.held = call.held
            if !call.startedAt.isEmpty { cur.startedAt = call.startedAt }
            if !call.deviceId.isEmpty { cur.deviceId = call.deviceId }
            current = cur
            if call.status == "connected" {
                markConnected()
            } else if type == "call_ended"
                || ["completed", "missed", "rejected", "busy", "failed"].contains(call.status) {
                cleanup(reason: call.status)
            }
        } else if call.direction == "inbound" && call.status == "ringing" && state == .idle {
            current = call
            seenActive = true
            callStartedAt = Date()
            state = .ringing
            startPolling()
        }
    }

    func answer() {
        guard state == .ringing, let call = current else { return }
        state = .connecting
        let gen = callGeneration
        Task {
            do {
                let api = try requireApi()
                let (mid, ls) = try await createMediaAndConnect(gen: gen)
                guard gen == callGeneration else {
                    await api.releaseMedia(mediaId: mid, lease: ls)
                    return
                }
                mediaId = mid; lease = ls
                let json = try await api.answerCall(callId: call.callId, mediaId: mid, lease: ls)
                guard gen == callGeneration else {
                    try? await api.hangupCall(callId: call.callId, lease: ls)
                    await api.releaseMedia(mediaId: mid, lease: ls)
                    return
                }
                var updated = CallInfo.from(json)
                if updated.callId.isEmpty { updated = current ?? updated }
                updated.mediaId = mid
                current = updated
            } catch {
                guard gen == callGeneration else { return }
                fail(error, prefix: "接听失败")
            }
        }
    }

    func reject() {
        guard let call = current else { return }
        Task {
            try? await requireApi().rejectCall(callId: call.callId, lease: lease)
            cleanup(reason: "rejected")
        }
    }

    func hangup() {
        guard let call = current else { cleanup(reason: "local_hangup"); return }
        Task {
            if !call.callId.isEmpty {
                try? await requireApi().hangupCall(callId: call.callId, lease: lease)
            }
            cleanup(reason: "local_hangup")
        }
    }

    func toggleHold() {
        guard let call = current, !call.callId.isEmpty, state == .connected else { return }
        Task {
            do {
                let api = try requireApi()
                if call.held { try await api.resumeCall(callId: call.callId, lease: lease) }
                else { try await api.holdCall(callId: call.callId, lease: lease) }
                current?.held.toggle()
            } catch let e as ApiError {
                lastError = e.message
            } catch {}
        }
    }

    func toggleMute() {
        muted.toggle()
        audioTrack?.isEnabled = !muted
    }

    func setSpeaker(_ on: Bool) {
        speakerOn = on
        let session = AVAudioSession.sharedInstance()
        let override: AVAudioSession.PortOverride = on ? .speaker : .none
        try? session.overrideOutputAudioPort(override)
    }

    func toggleSpeaker() { setSpeaker(!speakerOn) }

    func sendDtmf(_ digit: String) {
        guard let call = current, !call.callId.isEmpty else { return }
        Task {
            try? await requireApi().dtmf(callId: call.callId, digit: digit, lease: lease)
        }
    }

    func shutdown() {
        pollTask?.cancel()
        pollTask = nil
        closePeer()
    }

    // ------------------------------------------------------------ WebRTC

    private func requireApi() throws -> ApiClient {
        guard let api = apiProvider() else { throw ApiError(code: 401, message: "未登录") }
        return api
    }

    private func requestMicrophone() async throws {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized: return
        case .notDetermined:
            let ok = await AVCaptureDevice.requestAccess(for: .audio)
            if !ok { throw ApiError(code: -1, message: "没有麦克风权限，无法通话") }
        default:
            throw ApiError(code: -1, message: "没有麦克风权限，请在系统设置中开启")
        }
    }

    /// Create PeerConnection, gather ICE (host candidates only, LAN), POST offer, set answer.
    private func createMediaAndConnect(gen: Int? = nil) async throws -> (String, String?) {
        let api = try requireApi()
        try await requestMicrophone()
        if let gen, gen != callGeneration { throw ApiError(code: -1, message: "通话已取消") }

        if factory == nil {
            let f = RTCPeerConnectionFactory()
            factory = f
            let audioConstraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
            let src = f.audioSource(with: audioConstraints)
            audioSource = src
            audioTrack = f.audioTrack(with: src, trackId: "audio0")
        }
        guard let factory, let audioTrack else { throw ApiError(code: -1, message: "WebRTC 初始化失败") }
        closePeer()

        let config = RTCConfiguration()
        config.iceServers = []
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherOnce

        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: nil) else {
            throw ApiError(code: -1, message: "无法创建 PeerConnection")
        }
        peerConnection = pc

        audioTrack.isEnabled = true
        let tInit = RTCRtpTransceiverInit()
        tInit.direction = .sendRecv
        transceiver = pc.addTransceiver(with: audioTrack, init: tInit)

        // Offer with ICE gathered (GATHER_ONCE, non-trickle: candidates embedded in SDP).
        let offerConstraints = RTCMediaConstraints(
            mandatoryConstraints: ["OfferToReceiveAudio": "true"], optionalConstraints: nil)
        let offer = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<RTCSessionDescription, Error>) in
            pc.offer(for: offerConstraints) { desc, err in
                if let desc { cont.resume(returning: desc) }
                else { cont.resume(throwing: err ?? ApiError(code: -1, message: "createOffer 失败")) }
            }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setLocalDescription(offer) { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            }
        }
        // Wait up to 5 s for gathering to complete so the SDP contains all host candidates.
        let deadline = Date().addingTimeInterval(5)
        while pc.iceGatheringState != .complete && Date() < deadline {
            if let gen, gen != callGeneration { throw ApiError(code: -1, message: "通话已取消") }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard let local = pc.localDescription else { throw ApiError(code: -1, message: "缺少本地 SDP") }

        let media = try await api.createMedia(offerSdp: local.sdp)
        let answer = RTCSessionDescription(type: .answer, sdp: media.sdp)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            pc.setRemoteDescription(answer, completionHandler: { err in
                if let err { cont.resume(throwing: ApiError(code: -1, message: "远端 SDP 被拒绝: \(err.localizedDescription)")) }
                else { cont.resume() }
            })
        }

        beginCallAudio()
        return (media.mediaId, media.lease)
    }

    // NOTE: codec preference is left to negotiation (HiDeck's PSTN legs only
    // accept PCMU, so the answer always selects it; iOS WebRTC's sender API
    // does not expose setParameters in the prebuilt framework).

    /// Handset-style routing: voice-chat mode, earpiece by default.
    private func beginCallAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
        try? session.setActive(true)
        if speakerOn { try? session.overrideOutputAudioPort(.speaker) }
    }

    private func endCallAudio() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // ------------------------------------------------- active-call sync

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let self, self.state != .idle else { break }
                await self.syncWithServer()
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        seenActive = false
    }

    private func syncWithServer() async {
        guard var cur = current else { return }
        let arr: [JSON]
        do {
            arr = try await requireApi().phoneActiveCalls()
        } catch {
            return  // transient failure: keep the call, retry next tick
        }
        let found: JSON? = arr.first { o in
            let cid = jsonStr(o, "call_id")
            let peer = jsonStr(o, "peer", "callee")
            if !cur.callId.isEmpty { return cid == cur.callId }
            if !peer.isEmpty && peer == cur.peer { return true }
            return cur.direction == "outbound" && !cid.isEmpty
        }
        if let found {
            seenActive = true
            cur.callId = jsonStr(found, "call_id").nilIfEmpty ?? cur.callId
            cur.status = jsonStr(found, "status").nilIfEmpty ?? cur.status
            cur.deviceId = jsonStr(found, "device_id").nilIfEmpty ?? cur.deviceId
            cur.peer = (jsonStr(found, "peer", "callee").nilIfEmpty) ?? cur.peer
            current = cur
            if cur.status == "connected" { markConnected() }
        } else if state == .connected || state == .connecting || seenActive
                    || Date().timeIntervalSince(callStartedAt) > 25 {
            // Not on the server anymore: treat the call as finished remotely.
            cleanup(reason: "remote_end")
        }
    }

    // ------------------------------------------------------------ teardown

    private func markConnected() {
        guard state != .connected else { return }
        state = .connected
        connectedAt = Date()
    }

    private func cleanup(reason: String) {
        guard state != .idle else { return }
        callGeneration += 1
        stopPolling()
        closePeer()
        endCallAudio()
        if !mediaId.isEmpty {
            let mid = mediaId, ls = lease
            Task { [apiProvider] in
                if let api = apiProvider() { await api.releaseMedia(mediaId: mid, lease: ls) }
            }
        }
        mediaId = ""
        lease = nil
        current = nil
        connectedAt = nil
        muted = false
        state = .idle
    }

    private func closePeer() {
        peerConnection?.close()
        peerConnection = nil
        transceiver = nil
    }

    private func fail(_ error: Error, prefix: String) {
        cleanup(reason: "failed")
        let msg = (error as? ApiError)?.message ?? error.localizedDescription
        lastError = "\(prefix)：\(msg)"
    }
}
