import Foundation

/// SSE client for GET /api/phone/events?after_id=N (same stream the Android EventsService uses).
/// Auto-reconnects with the last seen event id; foreground only is fine for v1.
final class PhoneEventsStream {
    private var task: Task<Void, Never>?
    private var lastEventId: Int
    private let session: URLSession

    init(afterId: Int = 0) {
        lastEventId = afterId
        let cfg = URLSessionConfiguration.default
        // Long-lived stream: effectively no request timeout.
        cfg.timeoutIntervalForRequest = 24 * 3600
        cfg.timeoutIntervalForResource = 24 * 3600
        session = URLSession(configuration: cfg)
    }

    func start(base: String, token: String, onEvent: @escaping (JSON, Int) -> Void) {
        stop()
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.consumeOnce(base: base, token: token, onEvent: onEvent)
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func consumeOnce(base: String, token: String, onEvent: @escaping (JSON, Int) -> Void) async {
        let urlString = base + "/api/phone/events?after_id=\(lastEventId)"
        guard let url = URL(string: urlString) else { return }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue(String(lastEventId), forHTTPHeaderField: "Last-Event-ID")
        let bytes: URLSession.AsyncBytes
        do {
            bytes = try await session.bytes(for: req).0
        } catch {
            return
        }

        var currentId = lastEventId
        var dataLines: [String] = []

        func flush() {
            guard !dataLines.isEmpty else { return }
            let payload = dataLines.joined(separator: "\n")
            dataLines.removeAll()
            guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? JSON else { return }
            if currentId > lastEventId { lastEventId = currentId }
            onEvent(obj, currentId)
        }

        do {
            for try await line in bytes.lines {
                if Task.isCancelled { break }
                if line.isEmpty { flush(); continue }
                if line.hasPrefix("id:") {
                    let v = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    if let n = Int(v) { currentId = n }
                } else if line.hasPrefix("data:") {
                    dataLines.append(String(line.dropFirst(5).drop(while: { $0 == " " })))
                }
            }
        } catch {
            // stream broke: return and let the outer loop reconnect
        }
    }
}
