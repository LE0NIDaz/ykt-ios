import SwiftUI
import WebKit

/// 复用雨课堂官方网页登录：登录态落在 WKWebsiteDataStore，这里只把需要的两个 Cookie 读出来。
enum CookieVault {
    static func yuketangCookies() async -> [HTTPCookie] {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.getAllCookies { continuation.resume(returning: $0) }
        }
        return cookies.filter { $0.domain.contains("yuketang.cn") }
    }

    static func loginSession() async -> (sessionid: String, csrftoken: String?)? {
        let cookies = await yuketangCookies()
        guard let session = cookies.first(where: { $0.name == "sessionid" })?.value, !session.isEmpty else {
            return nil
        }
        let csrf = cookies.first(where: { $0.name == "csrftoken" })?.value
        return (session, csrf)
    }
}

struct WebLoginView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
