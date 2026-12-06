import SwiftUI

@main
struct HiDeckHandsetApp: App {
    @StateObject private var session = AppSession.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var session: AppSession

    var body: some View {
        ZStack {
            if session.isLoggedIn {
                MainView()
            } else {
                LoginView()
            }

            if session.callManager.state != .idle {
                CallOverlayView(cm: session.callManager)
            }
        }
        .onAppear { session.bootstrap() }
        .alert("提示", isPresented: errorBinding(session.lastError)) {
            Button("好") { session.lastError = nil }
        } message: {
            Text(session.lastError ?? "")
        }
    }

    private func errorBinding(_ value: String?) -> Binding<Bool> {
        Binding(get: { value != nil }, set: { if !$0 { session.lastError = nil } })
    }
}
