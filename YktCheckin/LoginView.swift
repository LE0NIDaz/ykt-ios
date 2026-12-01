import SwiftUI
import UIKit

@MainActor
final class LoginModel: ObservableObject {
    enum Method: String, CaseIterable, Identifiable {
        case qr = "二维码"
        case password = "账号密码"
        case sms = "短信"
        case cookie = "Cookie"
        var id: String { rawValue }
    }

    @Published var method: Method = .qr {
        didSet { if method != .qr { qrTask?.cancel(); qrTask = nil } }
    }
    @Published var account = ""
    @Published var password = ""
    @Published var code = ""
    @Published var cookie = ""
    @Published var status = "正在获取二维码…"
    @Published var debug: [String] = []
    @Published var busy = false
    @Published var qrImage: UIImage?
    @Published var finished = false
    @Published var showCaptcha = false

    let client: YktClient
    private var proofContinuation: CheckedContinuation<YktProof, Error>?
    private var qrTask: Task<Void, Never>?
    private var qrToken: String?
    private var pendingProof: YktProof?
    private var polling = false

    init(client: YktClient) {
        self.client = client
        client.onLog = { [weak self] line in
            Task { @MainActor in self?.appendDebug(line) }
        }
        beginQr()
    }

    // MARK: - 二维码

    private enum PollResult { case success, expired, failed }

    func beginQr() {
        qrTask?.cancel()
        qrTask = Task { [weak self] in await self?.runQr() }
    }

    private func stopQr() {
        qrTask?.cancel()
        qrTask = nil
    }

    /// 一轮：拿一张新码 → 用同一个 token 轮询到成功/过期。
    /// 服务端用 50001/400 表示这张码已经作废，这时必须换码并明确提示用户扫新的。
    private func runQr() async {
        var round = 0
        while !Task.isCancelled && !finished {
            round += 1
            if round > 6 {
                status = "二维码多次失效，点「刷新二维码」重试"
                return
            }
            status = round == 1 ? "正在获取二维码…" : "上一张已过期，已生成第 \(round) 张，请扫这张"
            let token: String
            do {
                let start = try await client.startQr()
                token = start.token
                qrToken = token
                qrImage = start.content.flatMap { QRCode.image($0) }
                if round == 1 { status = "用微信扫码授权" }
            } catch {
                status = "获取二维码失败：\(error.localizedDescription)"
                return
            }
            switch await pollOnce(token: token) {
            case .success, .failed:
                return
            case .expired:
                continue
            }
        }
    }

    private func pollOnce(token: String) async -> PollResult {
        guard !polling else { return .failed }
        polling = true
        defer { polling = false }
        var jitter = 0
        while !Task.isCancelled && !finished {
            do {
                try await client.waitQr(token: token)
            } catch {
                if Task.isCancelled { return .failed }
                let code = (error as? YktError)?.code ?? 0
                if code == 50001 || code == 400 {
                    return .expired
                }
                jitter += 1
                if jitter > 40 {
                    status = "网络一直不通，点「刷新二维码」重试"
                    return .failed
                }
                status = "等待扫码中…（网络抖动，重试 \(jitter)）"
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                continue
            }
            do {
                try await client.loadProfile()
                status = "登录成功：\(client.displayName)"
                finished = true
                stopQr()
            } catch {
                status = "扫码成功但取资料失败：\(error.localizedDescription)"
            }
            return .success
        }
        return .failed
    }

    /// 从后台切回来时补一次轮询（扫码时切去微信，App 会被挂起）。
    /// 关键：不要换码，继续用原来那张码的 token 轮询。
    func resume() {
        guard !finished, !polling else { return }
        guard let token = qrToken else { beginQr(); return }
        qrTask?.cancel()
        qrTask = Task { [weak self] in
            guard let self else { return }
            switch await self.pollOnce(token: token) {
            case .expired:
                await self.runQr()
            default:
                break
            }
        }
    }

    func appendDebug(_ line: String) {
        debug.append(line)
        if debug.count > 40 { debug.removeFirst(debug.count - 40) }
    }

    func copyDebug() {
        UIPasteboard.general.string = debug.joined(separator: "\n")
    }

    // MARK: - 账号密码 / 短信 / Cookie

    func loginWithPassword() {
        stopQr()
        let name = account.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { status = "请填写手机号或邮箱"; return }
        let digits = name.filter { $0.isNumber }
        guard name.contains("@") || digits.count == 11 else {
            status = "账号要填 11 位手机号，或邮箱（填学号是登不上的）"
            return
        }
        guard !password.isEmpty else { status = "请填写密码"; return }
        start { proof in
            try await self.client.loginPassword(account: name, password: self.password, proof: proof)
        }
    }

    func sendCode() {
        stopQr()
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
        stopQr()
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
                    proof = try await requestProof()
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
        stopQr()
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
    @Environment(\.scenePhase) private var scenePhase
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
                }

                switch model.method {
                case .qr:
                    Section {
                        QRCodeView(image: model.qrImage)
                            .frame(maxWidth: .infinity)
                        Button("刷新二维码") { model.beginQr() }
                    } footer: {
                        Text("只有一台手机时：先「保存到相册」，再用微信扫一扫 → 右上角相册 → 选这张码。扫码期间可以切到微信，回来会自动继续。")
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
                        Text("登录前会弹一次官方安全验证（腾讯验证码），这是雨课堂要求的。")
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
                        Text(model.status)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                }

                if !model.debug.isEmpty {
                    Section("请求记录") {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(model.debug.suffix(8).enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.caption2.monospaced())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        Button("复制请求记录") { model.copyDebug() }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { hideKeyboard() }
                }
            }
            .onChange(of: model.finished) { done in
                if done {
                    onFinished()
                    dismiss()
                }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .active { model.resume() }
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

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }
}
