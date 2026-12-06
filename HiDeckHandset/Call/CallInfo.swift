import Foundation

/// One call record / live call (fields parsed defensively like CallInfo.fromJson on Android).
struct CallInfo: Identifiable, Equatable {
    var callId: String
    var peer: String
    var direction: String   // inbound / outbound
    var status: String      // calling / ringing / connected / completed / missed / ...
    var held: Bool = false
    var mediaId: String = ""
    var startedAt: String = ""
    var endedAt: String = ""
    var deviceId: String = ""   // SIM/line (HiDeck device) this call used
    var recordingName: String = ""   // server-side recording file ("" = none)
    var durationSeconds: Int = 0

    var id: String { callId.isEmpty ? "\(peer)-\(startedAt)" : callId }
    var hasRecording: Bool { !recordingName.isEmpty }

    static func from(_ o: JSON) -> CallInfo {
        CallInfo(
            callId: jsonStr(o, "call_id"),
            peer: jsonStr(o, "peer", "number", "callee"),
            direction: jsonStr(o, "direction"),
            status: jsonStr(o, "status"),
            held: jsonBool(o, "held"),
            mediaId: jsonStr(o, "media_id"),
            startedAt: jsonStr(o, "started_at", "created_at"),
            endedAt: jsonStr(o, "ended_at"),
            deviceId: jsonStr(o, "device_id", "line_id"),
            recordingName: jsonStr(o, "recording_name"),
            durationSeconds: jsonInt(o, "duration_seconds")
        )
    }

    var statusLabel: String {
        switch status {
        case "calling": return "拨打中"
        case "dialing": return "拨号中"
        case "ringing": return direction == "inbound" ? "来电" : "振铃中"
        case "alerting": return "对方振铃"
        case "connected", "active": return "已接通"
        case "held": return "保持中"
        case "completed": return "已通话"
        case "missed": return "未接来电"
        case "rejected": return "已拒接"
        case "busy": return "忙线"
        case "failed": return "失败"
        default: return status
        }
    }

    var isInbound: Bool { direction == "inbound" }
}
