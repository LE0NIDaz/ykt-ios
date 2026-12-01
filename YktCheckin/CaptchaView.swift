import SwiftUI
import WebKit

/// 官方安全验证（腾讯验证码）：账号密码 / 短信登录前跑一次，拿到 ticket + randstr。
struct CaptchaView: UIViewRepresentable {
    let host: String
    let onProof: (YktProof) -> Void
    let onCancel: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "LoginChallenge")
        let configuration = WKWebViewConfiguration()
        configuration.userContentController = controller
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.isOpaque = false
        web.backgroundColor = UIColor(red: 0.969, green: 0.976, blue: 0.960, alpha: 1)
        web.loadHTMLString(Self.html, baseURL: URL(string: "https://\(host)/"))
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "LoginChallenge")
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        private let parent: CaptchaView
        private var finished = false

        init(_ parent: CaptchaView) { self.parent = parent }

        func userContentController(_ controller: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard !finished else { return }
            finished = true
            guard let body = message.body as? [String: Any] else {
                parent.onCancel("安全验证返回格式异常")
                return
            }
            let ret = (body["ret"] as? NSNumber)?.intValue ?? -1
            if ret == 0,
               let ticket = body["ticket"] as? String, !ticket.isEmpty,
               let rand = body["randstr"] as? String, !rand.isEmpty {
                parent.onProof(YktProof(ticket: ticket, rand: rand))
            } else if ret == 2 {
                parent.onCancel("已取消安全验证")
            } else {
                parent.onCancel("安全验证失败，请重试")
            }
        }
    }

    private static let html = """
    <!doctype html><html lang="zh-CN"><head>
    <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
    <style>html,body{margin:0;padding:0;height:100%;background:#f7f9f5;overflow:hidden}</style>
    </head><body>
    <script>
    function report(r){ try { window.webkit.messageHandlers.LoginChallenge.postMessage(r); } catch(e) {} }
    function start(){ try { new TencentCaptcha('2091064951', report, {needFeedBack:false}).show(); }
                      catch(e) { report({ret:-1}); } }
    </script>
    <script src="https://turing.captcha.qcloud.com/TCaptcha.js" onload="start()" onerror="report({ret:-1})"></script>
    </body></html>
    """
}
