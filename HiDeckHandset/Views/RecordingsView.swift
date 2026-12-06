import SwiftUI
import AVFoundation

/// Server-side call recordings, derived from the phone history (records
/// carrying `recording_name`). Streams MP3 from /api/phone/recordings/{name}.
struct RecordingsView: View {
    @EnvironmentObject var session: AppSession

    @State private var recordings: [CallInfo] = []
    @State private var loading = false
    @State private var playing: CallInfo?

    var body: some View {
        List {
            ForEach(recordings) { rec in
                Button {
                    playing = rec
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "play.circle.fill")
                            .foregroundColor(.red)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rec.peer.isEmpty ? "未知号码" : rec.peer)
                            Text(subtitle(rec)).font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        if rec.durationSeconds > 0 {
                            Text(String(format: "%d:%02d", rec.durationSeconds / 60, rec.durationSeconds % 60))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .foregroundColor(.primary)
            }
            if !loading && recordings.isEmpty {
                Text("暂无通话录音").foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("通话录音")
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $playing) { rec in
            RecordingPlayerSheet(record: rec).environmentObject(session)
        }
    }

    private func subtitle(_ c: CallInfo) -> String {
        let dev = session.deviceName(for: c.deviceId)
        let ts = c.startedAt.replacingOccurrences(of: "T", with: " ").prefix(19)
        return [dev.isEmpty ? nil : dev, ts.isEmpty ? nil : String(ts)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func load() async {
        guard let api = session.api, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            recordings = try await api.phoneHistory(limit: 200)
                .map { CallInfo.from($0) }
                .filter { $0.hasRecording }
        } catch {}
    }
}

// MARK: - Player sheet

struct RecordingPlayerSheet: View {
    let record: CallInfo
    @EnvironmentObject var session: AppSession
    @Environment(\.dismiss) private var dismiss

    @StateObject private var player = RecordingPlayer()
    @State private var shareURL: IdentifiableURL?
    @State private var errorMessage: String?

    struct IdentifiableURL: Identifiable { let url: URL; var id: URL { url } }

    var body: some View {
        NavigationView {
            VStack(spacing: 18) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 64))
                    .foregroundColor(.red.opacity(0.9))
                    .padding(.top, 20)

                VStack(spacing: 4) {
                    Text(record.peer.isEmpty ? "未知号码" : record.peer).font(.title3).bold()
                    Text(record.startedAt.replacingOccurrences(of: "T", with: " ").prefix(19))
                        .font(.caption).foregroundColor(.secondary)
                }

                if player.isReady {
                    VStack(spacing: 8) {
                        Slider(
                            value: Binding(get: { player.currentTime }, set: { player.seek(to: $0) }),
                            in: 0...max(player.duration, 0.1)
                        )
                        HStack {
                            Text(timeText(player.currentTime)).font(.caption.monospacedDigit())
                            Spacer()
                            Text(timeText(player.duration)).font(.caption.monospacedDigit())
                        }
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 4)
                    }
                    .padding(.horizontal, 30)

                    HStack(spacing: 50) {
                        Button {
                            player.toggle()
                        } label: {
                            Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 60))
                        }
                        .foregroundColor(.primary)

                        Button {
                            if let u = player.cachedFileURL { shareURL = IdentifiableURL(url: u) }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 30))
                        }
                        .foregroundColor(.primary)
                        .disabled(player.cachedFileURL == nil)
                    }
                } else {
                    ProgressView().padding(.top, 10)
                }

                Spacer()
            }
            .navigationTitle("通话录音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                if let api = session.api {
                    player.load(api: api, name: record.recordingName)
                }
            }
            .onDisappear { player.stop() }
            .sheet(item: $shareURL) { item in
                ShareSheet(items: [item.url])
            }
            .alert("错误", isPresented: .constant(player.errorMessage != nil)) {
                Button("好") { player.errorMessage = nil }
            } message: {
                Text(player.errorMessage ?? "")
            }
        }
        .navigationViewStyle(.stack)
    }

    private func timeText(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - AVPlayer wrapper

@MainActor
final class RecordingPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isReady = false
    @Published var isPlaying = false
    @Published var currentTime = 0.0
    @Published var duration = 0.0
    @Published var errorMessage: String?

    private var audioPlayer: AVAudioPlayer?
    private(set) var cachedFileURL: URL?

    func load(api: ApiClient, name: String) {
        guard audioPlayer == nil else { return }
        Task {
            do {
                let url = try await api.downloadRecording(name: name)
                cachedFileURL = url
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback)
                let player = try AVAudioPlayer(contentsOf: url)
                player.delegate = self
                player.prepareToPlay()
                audioPlayer = player
                duration = player.duration
                isReady = true
                player.play()
                isPlaying = true
                startTicker()
            } catch {
                errorMessage = "录音加载失败：\(error.localizedDescription)"
            }
        }
    }

    func toggle() {
        guard let audioPlayer else { return }
        if audioPlayer.isPlaying { audioPlayer.pause(); isPlaying = false }
        else { audioPlayer.play(); isPlaying = true }
    }

    func seek(to seconds: Double) {
        audioPlayer?.currentTime = seconds
        currentTime = seconds
    }

    func stop() {
        audioPlayer?.stop()
        audioPlayer = nil
        tickerTask?.cancel()
        isPlaying = false
    }

    private var tickerTask: Task<Void, Never>?

    private func startTicker() {
        tickerTask?.cancel()
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard let self else { return }
                guard let p = self.audioPlayer else { break }
                self.currentTime = p.currentTime
                if !p.isPlaying && p.currentTime >= p.duration - 0.2 {
                    self.isPlaying = false
                    break
                }
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.isPlaying = false }
    }
}

// MARK: - Share

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
