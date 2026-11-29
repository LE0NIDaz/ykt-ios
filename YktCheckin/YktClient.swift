import Foundation

struct YktLesson: Identifiable, Hashable {
    let id: String        // lessonId
    let courseId: String
    let name: String
}

enum YktError: LocalizedError {
    case notLoggedIn
    case http(Int)
    case api(String)
    case malformed(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "没有登录态：先打开网页登录一次"
        case .http(let code): return "HTTP \(code)（401/403 说明登录态失效）"
        case .api(let message): return message
        case .malformed(let message): return message
        }
    }
}

/// 雨课堂 HTTP 调用：登录态走 sessionid / x-csrftoken 请求头，
/// 课堂接口再叠一个 Authorization: Bearer（来自 /api/v3/lesson/checkin 的 set-auth 响应头）。
final class YktClient {
    static let services: [(name: String, host: String)] = [
        ("雨课堂", "www.yuketang.cn"),
        ("荷塘雨课堂", "pro.yuketang.cn"),
        ("长江雨课堂", "changjiang.yuketang.cn"),
        ("黄河雨课堂", "huanghe.yuketang.cn")
    ]

    let host: String
    private let session: URLSession
    private var sessionid: String?
    private var csrftoken: String?
    private var uid: String?
    private var bearer: String?
    private(set) var lessonId: String?

    init(host: String) {
        self.host = host
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.httpCookieAcceptPolicy = .never
        session = URLSession(configuration: config)
    }

    var hasLogin: Bool { sessionid != nil }

    func adopt(sessionid: String, csrftoken: String?) {
        self.sessionid = sessionid
        self.csrftoken = csrftoken
    }

    // MARK: - 接口

    @discardableResult
    func loadProfile() async throws -> String {
        let json = try await call("/v/course_meta/user_info")
        guard let data = json["data"] as? [String: Any],
              let profile = data["user_profile"] as? [String: Any],
              let id = text(profile["user_id"]) else {
            throw YktError.malformed("没拿到用户资料，登录态可能已失效")
        }
        uid = id
        return text(profile["name"]) ?? id
    }

    func liveLessons() async throws -> [YktLesson] {
        let json = try await call("/api/v3/classroom/on-lesson")
        guard let data = json["data"] as? [String: Any],
              let list = data["onLessonClassrooms"] as? [[String: Any]] else {
            throw YktError.malformed("课堂列表结构变了")
        }
        return list.compactMap { item in
            guard let lesson = text(item["lessonId"]), let course = text(item["courseId"]) else { return nil }
            let name = text(item["courseName"])
                ?? text(item["classroomName"])
                ?? text(item["course_name"])
                ?? "课堂 \(lesson)"
            return YktLesson(id: lesson, courseId: course, name: name)
        }
    }

    @discardableResult
    func checkin(lesson: String) async throws -> String {
        let (json, http) = try await callWithResponse(
            "/api/v3/lesson/checkin",
            method: "POST",
            body: ["source": 21, "lessonId": lesson, "joinIfNotIn": true]
        )
        let data = json["data"] as? [String: Any] ?? [:]
        let token = text(data["lessonToken"]) ?? ""
        if let auth = http.value(forHTTPHeaderField: "set-auth"), !auth.isEmpty {
            bearer = auth.replacingOccurrences(
                of: "Bearer ",
                with: "",
                options: [.caseInsensitive, .anchored]
            )
        }
        lessonId = lesson
        return token
    }

    func locationEligibility() async throws -> [String: Any] {
        let json = try await call("/api/v3/lesson/location-checkin/eligibility", classroom: true)
        return json["data"] as? [String: Any] ?? json
    }

    func submitLocation(lat: Double, lng: Double, address: String) async throws {
        guard let lessonId else { throw YktError.malformed("先签到进入课堂，再提交位置") }
        _ = try await call(
            "/api/v3/lesson/location-checkin/submit",
            method: "POST",
            body: ["lat": lat, "lng": lng, "lessonId": lessonId, "source": 54, "address": address],
            classroom: true
        )
    }

    // MARK: - 传输

    @discardableResult
    func call(
        _ path: String,
        method: String = "GET",
        body: [String: Any]? = nil,
        classroom: Bool = false
    ) async throws -> [String: Any] {
        let (json, _) = try await callWithResponse(path, method: method, body: body, classroom: classroom)
        return json
    }

    func callWithResponse(
        _ path: String,
        method: String = "GET",
        body: [String: Any]? = nil,
        classroom: Bool = false
    ) async throws -> ([String: Any], HTTPURLResponse) {
        let request = try makeRequest(path, method: method, body: body, classroom: classroom)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw YktError.malformed("响应无效")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw YktError.http(http.statusCode)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw YktError.http(http.statusCode)
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw YktError.malformed("返回的不是 JSON")
        }
        let code = (json["code"] as? NSNumber)?.intValue ?? 0
        if code != 0 {
            throw YktError.api(text(json["msg"]) ?? "业务错误 \(code)")
        }
        return (json, http)
    }

    private func makeRequest(
        _ path: String,
        method: String,
        body: [String: Any]?,
        classroom: Bool
    ) throws -> URLRequest {
        guard let base = URL(string: "https://\(host)"),
              let url = URL(string: path, relativeTo: base) else {
            throw YktError.malformed("接口地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.androidUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("vivo", forHTTPHeaderField: "brand")
        request.setValue("1610", forHTTPHeaderField: "buildnumber")
        request.setValue("client=app&tag=1.3.3&platform=Android", forHTTPHeaderField: "xtua")
        request.setValue("16", forHTTPHeaderField: "systemversion")
        request.setValue("true", forHTTPHeaderField: "isphysicaldevice")
        request.setValue("ykt", forHTTPHeaderField: "xtbz")
        request.setValue("app", forHTTPHeaderField: "x-client")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let sessionid { request.setValue(sessionid, forHTTPHeaderField: "sessionid") }
        if let csrftoken { request.setValue(csrftoken, forHTTPHeaderField: "x-csrftoken") }
        if let uid { request.setValue(uid, forHTTPHeaderField: "x-uid") }
        if classroom, let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private static let androidUserAgent =
        "Mozilla/5.0 (Linux; Android 16; V2352A Build/BP2A.250605.03; wv) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Version/4.0 Chrome/153.0.8010.36 Mobile Safari/537.36 "
        + "flutterApp Mobile flutterApp"

    private func text(_ value: Any?) -> String? {
        if let string = value as? String { return string.isEmpty ? nil : string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }
}
