import Foundation

struct YktLesson: Identifiable, Hashable {
    let id: String
    let courseId: String
    let name: String
}

struct YktSession: Codable {
    var host: String
    var sessionid: String = ""
    var csrftoken: String?
    var uid: String?
    var name: String?
}

struct YktProof {
    let ticket: String
    let rand: String
}

struct YktLocation {
    var signed = false
    var required = false
    var centerLat: Double?
    var centerLng: Double?
    var address = ""
}

enum YktError: LocalizedError {
    case http(Int)
    case api(Int, String)
    case malformed(String)
    case notLoggedIn
    case cancelled

    var code: Int {
        switch self {
        case .http(let status): return status
        case .api(let code, _): return code
        default: return 0
        }
    }

    var errorDescription: String? {
        switch self {
        case .http(let status): return "HTTP \(status)"
        case .api(let code, let message): return "\(message)（code \(code)）"
        case .malformed(let message): return message
        case .notLoggedIn: return "还没登录"
        case .cancelled: return "已取消"
        }
    }
}

/// 雨课堂 HTTP 客户端：原生登录（二维码/账号密码/短信/Cookie）。
/// Cookie 用 URLSession 的 Cookie 存储（和 OkHttp 一样会自动带 Cookie 头），
/// 同时把 sessionid 写进 Keychain，重启后重新灌回 Cookie 存储。
final class YktClient {
    static let services: [(name: String, host: String)] = [
        ("雨课堂", "www.yuketang.cn"),
        ("荷塘雨课堂", "pro.yuketang.cn"),
        ("长江雨课堂", "changjiang.yuketang.cn"),
        ("黄河雨课堂", "huanghe.yuketang.cn")
    ]

    let host: String
    private let session: URLSession
    private(set) var state: YktSession
    private var bearer: String?
    private(set) var lessonId: String?
    var onLog: ((String) -> Void)?

    init(host: String) {
        self.host = host
        self.state = YktSession(host: host)
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 60
        session = URLSession(configuration: config)
        restore()
        installCookies()
    }

    var isLoggedIn: Bool { !state.sessionid.isEmpty }
    var displayName: String { state.name ?? state.uid ?? "" }
    private var storageKey: String { "session.\(host)" }

    private var deviceId: String {
        let key = "pushDeviceId"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }

    // MARK: - 会话

    private func restore() {
        guard let raw = Keychain.get(storageKey),
              let data = raw.data(using: .utf8),
              let saved = try? JSONDecoder().decode(YktSession.self, from: data),
              saved.host == host else { return }
        state = saved
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(state),
              let raw = String(data: data, encoding: .utf8) else { return }
        Keychain.set(raw, for: storageKey)
    }

    /// 把 Keychain 里的会话灌回 URLSession 的 Cookie 存储。
    private func installCookies() {
        guard !state.sessionid.isEmpty else { return }
        var pairs: [(String, String)] = [("sessionid", state.sessionid)]
        if let csrf = state.csrftoken, !csrf.isEmpty { pairs.append(("csrftoken", csrf)) }
        for (name, value) in pairs {
            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: host,
                .path: "/",
                .secure: true,
                .expires: Date().addingTimeInterval(60 * 60 * 24 * 30)
            ]
            properties[.discard] = "FALSE"
            if let cookie = HTTPCookie(properties: properties) {
                HTTPCookieStorage.shared.setCookie(cookie)
            }
        }
    }

    /// 服务端 Set-Cookie 之后，把 Cookie 存储里的值同步回 state 并持久化。
    private func syncCookies(from url: URL?) {
        guard let url, let cookies = HTTPCookieStorage.shared.cookies(for: url) else { return }
        var changed = false
        for cookie in cookies {
            switch cookie.name {
            case "sessionid":
                if state.sessionid != cookie.value {
                    state.sessionid = cookie.value
                    changed = true
                }
            case "csrftoken":
                if state.csrftoken != cookie.value {
                    state.csrftoken = cookie.value
                    changed = true
                }
            default:
                break
            }
        }
        if changed {
            log("   会话 Cookie 已更新（\(cookies.count) 个）")
            if !state.sessionid.isEmpty { persist() }
        }
    }

    func logout() {
        state = YktSession(host: host)
        bearer = nil
        lessonId = nil
        Keychain.remove(storageKey)
        for cookie in HTTPCookieStorage.shared.cookies ?? [] where cookie.domain.contains("yuketang.cn") {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    func log(_ line: String) { onLog?(line) }

    // MARK: - 登录

    func startQr() async throws -> (token: String, content: String?, image: String?) {
        let (json, _) = try await call("/api/v3/user/login/pre-info")
        guard let data = json["data"] as? [String: Any],
              let token = text(data["token"]), !token.isEmpty else {
            throw YktError.malformed("二维码数据不完整")
        }
        return (token, text(data["qrContent"]), text(data["qrImage"]))
    }

    /// 等待扫码授权。服务端没扫时返回 50001（等待中），调用方应继续用同一个 token 轮询。
    func waitQr(token: String) async throws {
        _ = try await call("/api/v3/user/login", method: "POST",
                           body: ["token": token], timeout: 12)
    }

    func loginPassword(account: String, password: String, proof: YktProof) async throws {
        let email = account.contains("@")
        let body: [String: Any] = [
            "type": email ? 2 : 1,
            "phoneNumber": email ? "" : account,
            "email": email ? account : "",
            "password": password,
            "code": "",
            "pushDeviceId": deviceId,
            "ticket": proof.ticket,
            "rand": proof.rand
        ]
        _ = try await call("/api/v3/user/login/app", method: "POST", body: body)
    }

    func sendSmsCode(phone: String, proof: YktProof) async throws {
        _ = try await call("/api/v3/user/code/send", method: "POST", body: [
            "phoneNumber": phone, "email": "", "ticket": proof.ticket, "rand": proof.rand
        ])
    }

    func loginSms(phone: String, code: String, proof: YktProof) async throws {
        _ = try await call("/api/v3/user/code/verify", method: "POST", body: [
            "phoneNumber": phone, "email": "", "code": code
        ])
        _ = try await call("/api/v3/user/login/app", method: "POST", body: [
            "type": 3, "phoneNumber": phone, "email": "", "password": "", "code": code,
            "pushDeviceId": deviceId, "ticket": proof.ticket, "rand": proof.rand
        ])
    }

    /// 粘贴 Cookie 登录：只取 sessionid / csrftoken，并灌进 Cookie 存储。
    func loginCookie(_ raw: String) async throws {
        var found: [String: String] = [:]
        for part in raw.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, !pair[0].isEmpty else { continue }
            found[pair[0]] = pair[1]
        }
        guard let sid = found["sessionid"], !sid.isEmpty else {
            throw YktError.malformed("Cookie 里没有 sessionid，请复制完整的 Cookie 请求头")
        }
        state.sessionid = sid
        state.csrftoken = found["csrftoken"]
        installCookies()
        log("已写入 sessionid=\(sid.prefix(6))…")
    }

    @discardableResult
    func loadProfile() async throws -> YktSession {
        let (json, _) = try await call("/v/course_meta/user_info")
        guard let data = json["data"] as? [String: Any],
              let profile = data["user_profile"] as? [String: Any],
              let uid = text(profile["user_id"]) else {
            throw YktError.api(401, "登录态无效，请重新登录")
        }
        state.uid = uid
        state.name = text(profile["name"]) ?? uid
        persist()
        return state
    }

    // MARK: - 签到

    func liveLessons() async throws -> [YktLesson] {
        let (json, _) = try await call("/api/v3/classroom/on-lesson")
        guard let data = json["data"] as? [String: Any],
              let list = data["onLessonClassrooms"] as? [[String: Any]] else {
            throw YktError.malformed("课堂列表结构变了")
        }
        return list.compactMap { item in
            guard let lesson = text(item["lessonId"]), let course = text(item["courseId"]) else { return nil }
            let name = text(item["courseName"]) ?? text(item["classroomName"]) ?? text(item["course_name"]) ?? "课堂 \(lesson)"
            return YktLesson(id: lesson, courseId: course, name: name)
        }
    }

    @discardableResult
    func checkin(lesson: String) async throws -> String {
        let (json, http) = try await call("/api/v3/lesson/checkin", method: "POST",
                                          body: ["source": 21, "lessonId": lesson, "joinIfNotIn": true])
        let data = json["data"] as? [String: Any] ?? [:]
        if let auth = http.value(forHTTPHeaderField: "set-auth"), !auth.isEmpty {
            bearer = auth.replacingOccurrences(of: "Bearer ", with: "",
                                               options: [.caseInsensitive, .anchored])
            log("拿到课堂凭证")
        }
        lessonId = lesson
        return text(data["lessonToken"]) ?? ""
    }

    func locationInfo() async throws -> YktLocation {
        let (json, _) = try await call("/api/v3/lesson/location-checkin/eligibility", classroom: true)
        let data = json["data"] as? [String: Any] ?? [:]
        var info = YktLocation()
        info.signed = (data["signed"] as? Bool) ?? false
        info.required = (data["needLocationSignIn"] as? Bool) ?? false
        info.centerLat = (data["centerLat"] as? NSNumber)?.doubleValue
        info.centerLng = (data["centerLng"] as? NSNumber)?.doubleValue
        info.address = text(data["address"]) ?? ""
        return info
    }

    func submitLocation(lat: Double, lng: Double, address: String) async throws {
        guard let lessonId else { throw YktError.malformed("先签到进入课堂，再提交位置") }
        _ = try await call("/api/v3/lesson/location-checkin/submit", method: "POST", body: [
            "lat": lat, "lng": lng, "lessonId": lessonId, "source": 54, "address": address
        ], classroom: true)
    }

    // MARK: - 传输

    @discardableResult
    func call(_ path: String, method: String = "GET", body: [String: Any]? = nil,
              classroom: Bool = false, timeout: TimeInterval? = nil) async throws -> ([String: Any], HTTPURLResponse) {
        var request = try makeRequest(path, method: method, body: body, classroom: classroom)
        if let timeout { request.timeoutInterval = timeout }
        log("→ \(method) \(path)")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw YktError.malformed("响应无效") }
        syncCookies(from: request.url)
        guard (200..<300).contains(http.statusCode) else {
            let preview = String(data: data.prefix(180), encoding: .utf8)?
                .replacingOccurrences(of: "\n", with: " ") ?? ""
            log("← \(http.statusCode) \(preview)")
            throw YktError.http(http.statusCode)
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            log("← \(http.statusCode) 返回不是 JSON")
            throw YktError.malformed("返回不是 JSON")
        }
        let code = (json["code"] as? NSNumber)?.intValue ?? 0
        let message = text(json["msg"]) ?? ""
        if code != 0 {
            log("← \(http.statusCode) code=\(code) \(message)")
            throw YktError.api(code, message.isEmpty ? "业务错误" : message)
        }
        log("← \(http.statusCode) code=0")
        return (json, http)
    }

    private func makeRequest(_ path: String, method: String, body: [String: Any]?,
                             classroom: Bool) throws -> URLRequest {
        guard let base = URL(string: "https://\(host)"),
              let url = URL(string: path, relativeTo: base) else {
            throw YktError.malformed("接口地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("vivo", forHTTPHeaderField: "brand")
        request.setValue("1610", forHTTPHeaderField: "buildnumber")
        request.setValue("client=app&tag=1.3.3&platform=Android", forHTTPHeaderField: "xtua")
        request.setValue("16", forHTTPHeaderField: "systemversion")
        request.setValue("true", forHTTPHeaderField: "isphysicaldevice")
        request.setValue("ykt", forHTTPHeaderField: "xtbz")
        request.setValue("app", forHTTPHeaderField: "x-client")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !state.sessionid.isEmpty {
            request.setValue(state.sessionid, forHTTPHeaderField: "sessionid")
        }
        if let csrf = state.csrftoken, !csrf.isEmpty {
            request.setValue(csrf, forHTTPHeaderField: "x-csrftoken")
        }
        if let uid = state.uid {
            request.setValue(uid, forHTTPHeaderField: "x-uid")
        }
        if classroom, let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private static let userAgent =
        "Mozilla/5.0 (Linux; Android 16; V2352A Build/BP2A.250605.03; wv) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Version/4.0 Chrome/153.0.8010.36 Mobile Safari/537.36 "
        + "flutterApp Mobile flutterApp"

    private func text(_ value: Any?) -> String? {
        if let string = value as? String { return string.isEmpty ? nil : string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}
