import SwiftUI

@main
struct HiDeckHandsetApp: App {
    @StateObject private var session = AppSession.shared

    var body: some Scene {
        WindowGroup {
            RootView(cm: session.callManager)
                .environmentObject(session)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var session: AppSession
    /// Observing the call manager directly is essential: CallManager state changes
    /// must re-render this view, otherwise the call overlay appears late / never.
    @ObservedObject var cm: CallManager

    var body: some View {
        ZStack {
            if session.isLoggedIn {
                MainView()
            } else {
                LoginView()
            }

            if cm.state != .idle {
                CallOverlayView(cm: cm)
            }
        }
        .onAppear { session.bootstrap() }
        .alert("提示", isPresented: errorBinding(session.lastError)) {
            Button("好") { session.lastError = nil }
        } message: {
            Text(session.lastError ?? "")
        }
        .alert("提示", isPresented: errorBinding(cm.lastError, cm: cm)) {
            Button("好") { cm.lastError = nil }
        } message: {
            Text(cm.lastError ?? "")
        }
    }

    private func errorBinding(_ value: String?) -> Binding<Bool> {
        Binding(get: { value != nil }, set: { if !$0 { session.lastError = nil } })
    }

    private func errorBinding(_ value: String?, cm: CallManager) -> Binding<Bool> {
        Binding(get: { value != nil }, set: { if !$0 { cm.lastError = nil } })
    }
}
