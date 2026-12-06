import SwiftUI

struct LoginView: View {
    @EnvironmentObject var session: AppSession

    @State private var server = "http://10.0.0.15:7575"
    @State private var username = ""
    @State private var password = ""
    @State private var remember = true
    @State private var busy = false
    @State private var reachable: Bool?
    @State private var errorMessage: String?
    @State private var probeTask: Task<Void, Never>?

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Image(systemName: "phone.circle.fill")
                        .resizable().frame(width: 64, height: 64)
                        .foregroundColor(.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    Text("HiDeck 话机")
                        .font(.title2).bold()
                        .frame(maxWidth: .infinity)
                    Text("v1.0 · 需要可访问的 HiDeck 服务(http://host:7575)")
                        .font(.caption).foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                }

                Section {
                    TextField("服务器地址", text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("用户名", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密码", text: $password)
                    Toggle("记住密码", isOn: $remember)
                } header: {
                    HStack {
                        Text("登录")
                        Spacer()
                        statusDot
                    }
                }

                Button {
                    login()
                } label: {
                    HStack {
                        Spacer()
                        if busy { ProgressView() } else { Text("登 录").bold() }
                        Spacer()
                    }
                }
                .disabled(busy)

                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundColor(.red)
                }
            }
            .navigationTitle("HiDeck")
            .onAppear { restore() }
            .onDisappear { probeTask?.cancel() }
        }
        .navigationViewStyle(.stack)
    }

    private var statusDot: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(reachable == true ? Color.green : (reachable == false ? Color.red : Color.gray))
                .frame(width: 8, height: 8)
            Text(reachable == true ? "服务器已连通" : (reachable == false ? "网络未就绪" : "检测中…"))
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private func restore() {
        if let saved = UserDefaults.standard.string(forKey: "server"), !saved.isEmpty {
            server = saved
        }
        username = UserDefaults.standard.string(forKey: "saved_user") ?? ""
        if let savedPass = Keychain.get("password"), !savedPass.isEmpty {
            password = savedPass
            remember = true
        }
        startProbe()
    }

    private func startProbe() {
        probeTask?.cancel()
        probeTask = Task {
            while !Task.isCancelled {
                let ok = await AppSession.probeServer(server)
                if Task.isCancelled { return }
                reachable = ok
                // stored token + server reachable: enter directly
                if ok && session.isLoggedIn { return }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private func login() {
        guard !server.isEmpty, !username.isEmpty, !password.isEmpty else {
            errorMessage = "请填写服务器地址、用户名和密码"
            return
        }
        busy = true
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                try await session.login(server: server, username: username,
                                        password: password, remember: remember)
            } catch {
                errorMessage = "登录失败：\(error.localizedDescription)"
            }
        }
    }
}
