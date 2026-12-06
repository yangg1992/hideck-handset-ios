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
                } else if showKeypad {
                    keypadGrid
                    bottomControlRow
                    hangupRow
                } else {
                    controlsGrid
                    hangupRow
                }

                Spacer()
            }
            .padding()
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

    /// iOS Phone-style 3×2 control grid.
    private var controlsGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(84), spacing: 26), count: 3),
                  spacing: 26) {
            controlButton(cm.muted ? "静音中" : "静音",
                          system: cm.muted ? "mic.slash.fill" : "mic.fill",
                          active: cm.muted) { cm.toggleMute() }
            controlButton("键盘", system: "dialpad", active: showKeypad) {
                withAnimation(.easeInOut(duration: 0.2)) { showKeypad = true }
            }
            controlButton("免提", system: "speaker.wave.2.fill",
                          active: cm.speakerOn) { cm.toggleSpeaker() }
            // Recording is fixed server-side when the call is placed; show its state.
            controlButton("录音", system: "record.circle",
                          active: cm.recordEnabled, activeColor: .red) {
                cm.lastError = "录音在拨号时决定（服务器侧录音），通话中不可更改"
            }
            controlButton((cm.current?.held ?? false) ? "恢复" : "保持",
                          system: "pause.circle",
                          active: cm.current?.held ?? false) { cm.toggleHold() }
            // Red hangup occupies the 6th cell, like the native UI.
            Button(action: { cm.hangup() }) {
                VStack(spacing: 8) {
                    Image(systemName: "phone.down.fill").font(.title2)
                        .foregroundColor(.white)
                        .frame(width: 74, height: 74)
                        .background(Circle().fill(Color.red))
                    Text("挂断").font(.caption).foregroundColor(.white)
                }
            }
        }
    }

    /// Row shown under the open keypad (native style).
    private var bottomControlRow: some View {
        HStack(spacing: 26) {
            controlButton(cm.muted ? "静音中" : "静音",
                          system: cm.muted ? "mic.slash.fill" : "mic.fill",
                          active: cm.muted) { cm.toggleMute() }
            controlButton("键盘", system: "dialpad", active: true) {
                withAnimation(.easeInOut(duration: 0.2)) { showKeypad = false }
            }
            controlButton("免提", system: "speaker.wave.2.fill",
                          active: cm.speakerOn) { cm.toggleSpeaker() }
            controlButton("录音", system: "record.circle",
                          active: cm.recordEnabled, activeColor: .red) {
                cm.lastError = "录音在拨号时决定（服务器侧录音），通话中不可更改"
            }
        }
        .padding(.top, 6)
    }

    /// Large circular DTMF keys, iOS dialer style: white digit + tiny red letters.
    private var keypadGrid: some View {
        let keys: [(String, String)] = [
            ("1", ""), ("2", "ABC"), ("3", "DEF"),
            ("4", "GHI"), ("5", "JKL"), ("6", "MNO"),
            ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"),
            ("*", ""), ("0", "+"), ("#", ""),
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(80), spacing: 20), count: 3),
                         spacing: 20) {
            ForEach(keys, id: \.0) { key in
                Button {
                    cm.sendDtmf(key.0)
                } label: {
                    ZStack {
                        Circle().fill(Color.white.opacity(0.12))
                            .frame(width: 74, height: 74)
                        VStack(spacing: 1) {
                            Text(key.0)
                                .font(.system(size: 34, weight: .regular))
                                .foregroundColor(.white)
                            if !key.1.isEmpty {
                                Text(key.1)
                                    .font(.system(size: 10, weight: .bold))
                                    .tracking(1.2)
                                    .foregroundColor(Color(red: 1.0, green: 0.35, blue: 0.4))
                            }
                        }
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private var hangupRow: some View {
        // Hangup lives inside controlsGrid; keep spacing when keypad is open.
        Group {
            if showKeypad {
                Button(action: { cm.hangup() }) {
                    VStack(spacing: 8) {
                        Image(systemName: "phone.down.fill").font(.title2)
                            .foregroundColor(.white)
                            .frame(width: 74, height: 74)
                            .background(Circle().fill(Color.red))
                        Text("挂断").font(.caption).foregroundColor(.white)
                    }
                }
                .padding(.top, 6)
            } else {
                Color.clear.frame(height: 0)
            }
        }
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

    private func controlButton(_ label: String, system: String, active: Bool,
                               activeColor: Color = .white,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: system).font(.title2)
                    .foregroundColor(active ? (activeColor == .red ? .red : .black) : .white)
                    .frame(width: 74, height: 74)
                    .background(
                        Circle().fill(
                            active && activeColor == .red
                                ? Color.red.opacity(0.25)
                                : active ? Color.white : Color.white.opacity(0.12)
                        )
                    )
                Text(label).font(.caption).foregroundColor(.white)
            }
        }
    }
}
