import SwiftUI

/// Full-screen call overlay driven by CallManager state (outgoing/ringing/connected).
struct CallOverlayView: View {
    @EnvironmentObject var session: AppSession
    @ObservedObject var cm: CallManager

    init(cm: CallManager) {
        self.cm = cm
    }

    @State private var showKeypad = false
    @State private var now = Date()
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.opacity(0.96).ignoresSafeArea()

            VStack(spacing: 20) {
                Spacer()

                Text(peerName)
                    .font(.title).bold().foregroundColor(.white)
                Text(cm.current.flatMap { $0.deviceId.isEmpty ? nil : session.deviceName(for: $0.deviceId) } ?? "")
                    .font(.caption).foregroundColor(.secondary)
                statusLine
                    .foregroundColor(statusColor)
                    .padding(.top, 2)

                if cm.state == .connected {
                    Text(timerText).font(.system(.title3, design: .monospaced)).foregroundColor(.white)
                }

                Spacer()

                if cm.state == .ringing && cm.current?.isInbound == true {
                    answerRejectRow
                } else {
                    controlsRow
                    hangupRow
                }

                Spacer()
            }
            .padding()

            if showKeypad { dtmfSheet }
        }
        .onReceive(ticker) { now = $0 }
    }

    // MARK: pieces

    private var peerName: String {
        cm.current?.peer.nilIfEmpty ?? "未知号码"
    }

    private var statusLine: some View {
        let base: String
        switch cm.state {
        case .outgoing: base = "拨打中…"
        case .ringing: base = cm.current?.isInbound == true ? "来电" : "振铃中…"
        case .connecting: base = "接通中…"
        case .connected: base = cm.current?.held == true ? "保持中" : "已接通"
        default: base = ""
        }
        return Text(base)
    }

    private var statusColor: Color {
        cm.state == .connected ? .green : .white
    }

    private var timerText: String {
        guard let started = cm.connectedAt else { return "00:00" }
        let s = max(0, Int(now.timeIntervalSince(started)))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    private var answerRejectRow: some View {
        HStack(spacing: 60) {
            bigButton("拒接", system: "phone.down.fill", color: .red) { cm.reject() }
            bigButton("接听", system: "phone.fill", color: .green) { cm.answer() }
        }
    }

    private var controlsRow: some View {
        HStack(spacing: 24) {
            smallButton(cm.muted ? "静音中" : "静音",
                        system: cm.muted ? "mic.slash.fill" : "mic.fill",
                        active: cm.muted) { cm.toggleMute() }
            smallButton((cm.current?.held ?? false) ? "恢复" : "保持",
                        system: "pause.circle",
                        active: cm.current?.held ?? false) { cm.toggleHold() }
            smallButton("键盘", system: "dialpad", active: showKeypad) {
                withAnimation { showKeypad.toggle() }
            }
            smallButton("免提", system: "speaker.wave.2.fill",
                        active: cm.speakerOn) { cm.toggleSpeaker() }
            // Recording is started server-side when the call is placed; show its state.
            smallButton("录音", system: "record.circle",
                        active: cm.recordEnabled) {
                cm.lastError = "录音在拨号时决定（服务器侧录音），通话中不可更改"
            }
        }
    }

    private var hangupRow: some View {
        bigButton("挂断", system: "phone.down.fill", color: .red) { cm.hangup() }
            .padding(.top, 8)
    }

    private func bigButton(_ label: String, system: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: system).font(.title)
                    .foregroundColor(.white)
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(color))
                Text(label).font(.caption).foregroundColor(.white)
            }
        }
    }

    private func smallButton(_ label: String, system: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: system).font(.title3)
                    .foregroundColor(active ? .black : .white)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(active ? Color.white : Color.white.opacity(0.15)))
                Text(label).font(.caption2).foregroundColor(.white)
            }
        }
    }

    private var dtmfSheet: some View {
        VStack {
            Spacer()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 12) {
                ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"], id: \.self) { d in
                    Button {
                        cm.sendDtmf(d)
                    } label: {
                        Text(d).font(.title2).foregroundColor(.white)
                            .frame(width: 64, height: 56)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.15)))
                    }
                }
            }
            .padding()
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.12)))
            .padding(.horizontal, 40)
            .padding(.bottom, 24)
        }
    }
}
