import SwiftUI

struct ContentView: View {
    @State private var serviceIndex = 0
    @State private var logLines: [String] = []
    @State private var lessons: [YktLesson] = []
    @State private var busy = false
    @State private var showLogin = false
    @State private var userName = ""
    @State private var latitude = "22.3691"
    @State private var longitude = "113.5477"
    @State private var address = ""
    @State private var client: YktClient?

    private var service: (name: String, host: String) { YktClient.services[serviceIndex] }

    var body: some View {
        NavigationStack {
            Form {
                Section("雨课堂版本") {
                    Picker("服务器", selection: $serviceIndex) {
                        ForEach(Array(YktClient.services.enumerated()), id: \.offset) { index, item in
                            Text(item.name).tag(index)
                        }
                    }
                    .onChange(of: serviceIndex) { _ in
                        client = nil
                        lessons = []
                        userName = ""
                    }
                }

                Section("登录") {
                    Text(userName.isEmpty ? "未读取登录态" : "已登录：\(userName)")
                        .foregroundStyle(userName.isEmpty ? .secondary : .primary)
                    Button("打开雨课堂网页登录") { showLogin = true }
                    Button("读取登录态并刷新课堂") { Task { await bootstrap() } }
                        .disabled(busy)
                }

                Section("正在上课") {
                    if lessons.isEmpty {
                        Text("点上面「读取登录态并刷新课堂」")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(lessons) { lesson in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(lesson.name)
                                Text("lesson \(lesson.id)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("签到") { Task { await checkin(lesson) } }
                                .buttonStyle(.borderedProminent)
                                .disabled(busy)
                        }
                    }
                }

                Section("位置签到（可选）") {
                    TextField("纬度", text: $latitude)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("经度", text: $longitude)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("地址（可留空）", text: $address)
                    Button("提交位置签到") { Task { await location() } }
                        .disabled(busy)
                }

                Section("日志") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(logLines.indices, id: \.self) { index in
                                Text(logLines[index])
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 180)
                    Button("清空日志") { logLines = [] }
                }
            }
            .navigationTitle("雨课堂签到")
            .sheet(isPresented: $showLogin) {
                NavigationStack {
                    WebLoginView(url: URL(string: "https://\(service.host)/")!)
                        .ignoresSafeArea()
                        .navigationTitle("登录 \(service.name)")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") {
                                    showLogin = false
                                    Task { await bootstrap(afterLogin: true) }
                                }
                            }
                        }
                }
            }
        }
    }

    @MainActor private func log(_ text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        logLines.append("[\(formatter.string(from: Date()))] \(text)")
    }

    @MainActor private func currentClient() -> YktClient {
        if let client { return client }
        let fresh = YktClient(host: service.host)
        client = fresh
        return fresh
    }

    @MainActor private func adoptCookies(into target: YktClient) async -> Bool {
        guard let session = await CookieVault.loginSession() else {
            log("没读到 sessionid：先点「打开雨课堂网页登录」登录一次")
            return false
        }
        target.adopt(sessionid: session.sessionid, csrftoken: session.csrftoken)
        log("已读取登录态：sessionid=\(session.sessionid.prefix(5))… csrftoken=\(session.csrftoken == nil ? "无" : "有")")
        return true
    }

    @MainActor private func bootstrap(afterLogin: Bool = false) async {
        let target = currentClient()
        busy = true
        defer { busy = false }
        do {
            if !target.hasLogin || afterLogin {
                guard await adoptCookies(into: target) else { return }
            }
            userName = try await target.loadProfile()
            log("登录用户：\(userName)")
            lessons = try await target.liveLessons()
            log("正在上课 \(lessons.count) 个课堂")
        } catch {
            log("失败：\(error.localizedDescription)")
        }
    }

    @MainActor private func checkin(_ lesson: YktLesson) async {
        let target = currentClient()
        busy = true
        defer { busy = false }
        do {
            let token = try await target.checkin(lesson: lesson.id)
            log("已提交签到：\(lesson.name)")
            log("lessonToken=\(token.isEmpty ? "（空）" : String(token.prefix(8)) + "…")")
        } catch {
            log("签到失败：\(error.localizedDescription)")
        }
    }

    @MainActor private func location() async {
        let target = currentClient()
        busy = true
        defer { busy = false }
        do {
            let info = try await target.locationEligibility()
            log("位置签到接口可用，字段：\(info.keys.sorted().joined(separator: ", "))")
            guard let lat = Double(latitude), let lng = Double(longitude) else {
                log("坐标格式不对")
                return
            }
            try await target.submitLocation(lat: lat, lng: lng, address: address)
            log("位置签到已提交：\(lat), \(lng)")
        } catch {
            log("位置签到失败：\(error.localizedDescription)")
        }
    }
}

#Preview {
    ContentView()
}
