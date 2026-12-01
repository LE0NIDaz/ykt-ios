import SwiftUI

@MainActor
final class LoginModel: ObservableObject {
    enum Method: String, CaseIterable, Identifiable {
        case qr = "二维码"
        case password = "账号密码"
        case sms = "短信"
        case cookie = "Cookie"
        var id: String { rawValue }
    }

    @Published var method: Method = .qr
    @Published var account = ""
    @Published var password = ""
    @Published var code = ""
    @Published var cookie = ""
    @Published var status = ""
    @Published var busy = false
    @Published var qrImage: UIImage?
    @Published var finished = false
    @Published var showCaptcha = false

    let client: YktClient
    private var proofContinuation: CheckedContinuation<YktProof, Error>?
    private var qrTask: Task<Void, Never>?
    private var pendingProof: YktProof?

    init(client: YktClient) {
        self.client = client
        beginQr()
    }

    func beginQr() {
        qrTask?.cancel()
        qrTask = Task { [weak self] in
            guard let self else { return }
            await self.runQr()
        }
    }

    private func runQr() async {
        busy = true
        defer { busy = false }
        status = "正在获取二维码…"
        var round = 0
        while !Task.isCancelled && round < 20 {
            round += 1
            do {
                let start = try await client.startQr()
                qrImage = start.content.flatMap { QRCode.image($0) }
                status = "用微信或雨课堂扫码授权（二维码约 2 分钟有效）"
                try await client.waitQr(token: start.token)
                try await client.loadProfile()
                status = "登录成功：\(client.displayName)"
                finished = true
                return
            } catch {
                if Task.isCancelled { return }
                if (error as? YktError)?.code == 50001 {
                    status = "二维码过期，正在换一张新的…"
                    continue
                }
                status = "二维码登录失败：\(error.localizedDescription)"
                return
            }
        }
        status = "二维码多次超时，点「刷新二维码」重试"
    }

    func loginWithPassword() {
        let name = account.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { status = "请填写手机号或邮箱"; return }
        guard !password.isEmpty else { status = "请填写密码"; return }
        start { proof in
            try await self.client.loginPassword(account: name, password: self.password, proof: proof)
        }
    }

    func sendCode() {
        let phone = account.trimmingCharacters(in: .whitespaces)
        guard phone.count == 11 else { status = "请填写 11 位手机号"; return }
        Task {
            busy = true
            defer { busy = false }
            do {
                status = "正在打开官方安全验证…"
                let proof = try await requestProof()
                status = "正在发送验证码…"
                try await client.sendSmsCode(phone: phone, proof: proof)
                pendingProof = proof
                status = "验证码已发送，请查看短信"
            } catch {
                status = "发送失败：\(error.localizedDescription)"
            }
        }
    }

    func loginWithSms() {
        let phone = account.trimmingCharacters(in: .whitespaces)
        guard phone.count == 11 else { status = "请填写 11 位手机号"; return }
        guard code.count >= 4 else { status = "请填写短信验证码"; return }
        Task {
            busy = true
            defer { busy = false }
            do {
                let proof: YktProof
                if let pendingProof {
                    proof = pendingProof
                } else {
                    status = "正在打开官方安全验证…"
                    proof = try await self.requestProof()
                }
                status = "正在登录…"
                try await client.loginSms(phone: phone, code: code, proof: proof)
                try await client.loadProfile()
                status = "登录成功：\(client.displayName)"
                finished = true
            } catch {
                status = "登录失败：\(error.localizedDescription)"
            }
        }
    }

    func loginWithCookie() {
        let raw = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { status = "请粘贴 Cookie"; return }
        Task {
            busy = true
            defer { busy = false }
            do {
                status = "正在校验 Cookie…"
                try await client.loginCookie(raw)
                try await client.loadProfile()
                status = "登录成功：\(client.displayName)"
                finished = true
            } catch {
                client.logout()
                status = "登录失败：\(error.localizedDescription)"
            }
        }
    }

    private func start(_ action: @escaping (YktProof) async throws -> Void) {
        Task {
            busy = true
            defer { busy = false }
            do {
                status = "正在打开官方安全验证…"
                let proof = try await requestProof()
                status = "正在登录…"
                try await action(proof)
                try await client.loadProfile()
                status = "登录成功：\(client.displayName)"
                finished = true
            } catch {
                status = "登录失败：\(error.localizedDescription)"
            }
        }
    }

    private func requestProof() async throws -> YktProof {
        try await withCheckedThrowingContinuation { continuation in
            proofContinuation = continuation
            showCaptcha = true
        }
    }

    func captchaVerified(_ proof: YktProof) {
        showCaptcha = false
        proofContinuation?.resume(returning: proof)
        proofContinuation = nil
    }

    func captchaCancelled(_ reason: String) {
        showCaptcha = false
        proofContinuation?.resume(throwing: YktError.cancelled)
        proofContinuation = nil
        status = reason
    }
}

struct LoginView: View {
    @StateObject private var model: LoginModel
    @Environment(\.dismiss) private var dismiss
    let onFinished: () -> Void

    init(client: YktClient, onFinished: @escaping () -> Void) {
        _model = StateObject(wrappedValue: LoginModel(client: client))
        self.onFinished = onFinished
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("登录方式", selection: $model.method) {
                        ForEach(LoginModel.Method.allCases) { method in
                            Text(method.rawValue).tag(method)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: model.method) { value in
                        if value == .qr { model.beginQr() }
                    }
                }

                switch model.method {
                case .qr:
                    Section {
                        QRCodeView(image: model.qrImage)
                            .frame(maxWidth: .infinity)
                        Button("刷新二维码") { model.beginQr() }
                            .disabled(model.busy)
                    } footer: {
                        Text("用另一台设备的微信或雨课堂扫码；只有一台手机时，点「保存到相册」，再用微信扫一扫从相册选码。")
                    }
                case .password:
                    Section {
                        TextField("手机号或邮箱", text: $model.account)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("密码", text: $model.password)
                        Button("登录") { model.loginWithPassword() }
                            .disabled(model.busy)
                    } footer: {
                        Text("登录前会弹出一次官方安全验证（腾讯验证码），这是雨课堂自己要求的。")
                    }
                case .sms:
                    Section {
                        TextField("手机号", text: $model.account)
                            .keyboardType(.numberPad)
                        HStack {
                            TextField("验证码", text: $model.code)
                                .keyboardType(.numberPad)
                            Button("发送") { model.sendCode() }
                                .disabled(model.busy)
                        }
                        Button("登录") { model.loginWithSms() }
                            .disabled(model.busy)
                    }
                case .cookie:
                    Section {
                        TextEditor(text: $model.cookie)
                            .frame(minHeight: 110)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("用 Cookie 登录") { model.loginWithCookie() }
                            .disabled(model.busy)
                    } footer: {
                        Text("只取 sessionid 和 csrftoken，格式 a=b; c=d。")
                    }
                }

                if !model.status.isEmpty {
                    Section {
                        Text(model.status).font(.footnote)
                    }
                }
            }
            .navigationTitle("登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onChange(of: model.finished) { done in
                if done {
                    onFinished()
                    dismiss()
                }
            }
            .sheet(isPresented: $model.showCaptcha) {
                NavigationStack {
                    CaptchaView(host: model.client.host,
                                onProof: { model.captchaVerified($0) },
                                onCancel: { model.captchaCancelled($0) })
                        .ignoresSafeArea()
                        .navigationTitle("官方安全验证")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
    }
}
