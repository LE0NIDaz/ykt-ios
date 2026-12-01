import SwiftUI
import UIKit

struct LogLine: Identifiable {
    let id = UUID()
    let time: String
    let text: String
    let bad: Bool
}

@MainActor
final class ContentModel: ObservableObject {
    @Published var hostIndex = 0 { didSet { rebuildClient() } }
    @Published var logs: [LogLine] = []
    @Published var lessons: [YktLesson] = []
    @Published var busy = false
    @Published var sessionName = ""
    @Published var showLogin = false
    @Published var info: YktLocation?
    @Published var latitude = ""
    @Published var longitude = ""
    @Published var address = ""
    @Published var copied = false

    private(set) var client = YktClient(host: YktClient.services[0].host)

    init() {
        attach()
        if client.isLoggedIn {
            Task { await refresh() }
        }
    }

    var hostLabel: String { YktClient.services[hostIndex].name }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    func append(_ text: String, bad: Bool = false) {
        logs.append(LogLine(time: Self.clock.string(from: Date()), text: text, bad: bad))
        if logs.count > 500 { logs.removeFirst(logs.count - 500) }
    }

    private func attach() {
        client.onLog = { [weak self] line in
            Task { @MainActor in self?.append(line) }
        }
    }

    private func rebuildClient() {
        client = YktClient(host: YktClient.services[hostIndex].host)
        sessionName = ""
        lessons = []
        info = nil
        attach()
        if client.isLoggedIn {
            Task { await refresh() }
        }
    }

    func refresh() async {
        busy = true
        defer { busy = false }
        do {
            let session = try await client.loadProfile()
            sessionName = session.name ?? session.uid ?? ""
            lessons = try await client.liveLessons()
            append("正在上课 \(lessons.count) 个课堂")
        } catch {
            sessionName = ""
            append("刷新失败：\(error.localizedDescription)", bad: true)
        }
    }

    func signedIn(lesson: YktLesson) async {
        busy = true
        defer { busy = false }
        do {
            let token = try await client.checkin(lesson: lesson.id)
            append("已提交签到：\(lesson.name)（lessonToken \(token.isEmpty ? "空" : "已返回")）")
        } catch {
            append("签到失败：\(error.localizedDescription)", bad: true)
        }
    }

    func queryLocation() async {
        busy = true
        defer { busy = false }
        do {
            let state = try await client.locationInfo()
            info = state
            if let lat = state.centerLat, latitude.isEmpty {
                latitude = String(format: "%.6f", lat)
            }
            if let lng = state.centerLng, longitude.isEmpty {
                longitude = String(format: "%.6f", lng)
            }
            if address.isEmpty { address = state.address }
            append("位置签到状态：已签=\(state.signed ? "是" : "否")，需要签到=\(state.required ? "是" : "否")")
            if let lat = state.centerLat, let lng = state.centerLng {
                append("课堂坐标：\(String(format: "%.6f", lat)), \(String(format: "%.6f", lng)) \(state.address)")
            }
        } catch {
            append("查询位置签到失败：\(error.localizedDescription)", bad: true)
        }
    }

    func submitLocation() async {
        guard let lat = Double(latitude), let lng = Double(longitude) else {
            append("坐标格式不对，要写成 22.369100 这样", bad: true)
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await client.submitLocation(lat: lat, lng: lng, address: address)
            append("位置签到已提交：\(lat), \(lng)")
            await queryLocation()
        } catch {
            append("位置签到失败：\(error.localizedDescription)", bad: true)
        }
    }

    func logout() {
        client.logout()
        sessionName = ""
        lessons = []
        info = nil
        latitude = ""
        longitude = ""
        address = ""
        append("已退出登录")
    }

    func copyLogs() {
        let text = logs.map { "[\($0.time)] \($0.text)" }.joined(separator: "\n")
        UIPasteboard.general.string = text
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.copied = false
        }
    }

    func clearLogs() { logs.removeAll() }
}

struct ContentView: View {
    @StateObject private var model = ContentModel()

    var body: some View {
        NavigationStack {
            Form {
                Section("雨课堂版本") {
                    Picker("服务器", selection: $model.hostIndex) {
                        ForEach(Array(YktClient.services.enumerated()), id: \.offset) { index, item in
                            Text(item.name).tag(index)
                        }
                    }
                }

                Section("账号") {
                    Text(model.sessionName.isEmpty ? "未登录" : "已登录：\(model.sessionName)")
                        .foregroundStyle(model.sessionName.isEmpty ? .secondary : .primary)
                    if model.sessionName.isEmpty {
                        Button("登录") { model.showLogin = true }
                    } else {
                        Button("刷新课堂") { Task { await model.refresh() } }
                            .disabled(model.busy)
                        Button("退出登录", role: .destructive) { model.logout() }
                    }
                }

                Section("正在上课") {
                    if model.lessons.isEmpty {
                        Text(model.sessionName.isEmpty ? "先登录" : "暂无正在进行的课堂")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.lessons) { lesson in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(lesson.name)
                                Text("lesson \(lesson.id)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("签到") { Task { await model.signedIn(lesson: lesson) } }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.busy)
                        }
                    }
                }

                Section {
                    Button("查询位置签到状态") { Task { await model.queryLocation() } }
                        .disabled(model.busy)
                    if let info = model.info {
                        Text("已签：\(info.signed ? "是" : "否")　需要签到：\(info.required ? "是" : "否")")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let lat = info.centerLat, let lng = info.centerLng {
                            Text("课堂坐标：\(String(format: "%.6f", lat)), \(String(format: "%.6f", lng))")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    TextField("纬度，例如 22.369100", text: $model.latitude)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("经度，例如 113.547700", text: $model.longitude)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("地址（可留空）", text: $model.address)
                    Button("提交位置签到") { Task { await model.submitLocation() } }
                        .disabled(model.busy)
                } header: {
                    Text("位置签到（可选）")
                } footer: {
                    Text("先点「签到」进入课堂，再查位置签到。课堂坐标会自动填进来，也可以自己改——雨课堂只按你上报的坐标算，不会读手机定位。")
                }

                Section("日志") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(model.logs) { line in
                                Text("[\(line.time)] \(line.text)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(line.bad ? Color.red : Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(height: 220)
                    HStack {
                        Button(model.copied ? "已复制" : "复制全部日志") { model.copyLogs() }
                        Spacer()
                        Button("清空") { model.clearLogs() }
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("雨课堂签到")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                        to: nil, from: nil, for: nil)
                    }
                }
            }
            .sheet(isPresented: $model.showLogin) {
                LoginView(client: model.client) {
                    Task { await model.refresh() }
                }
            }
        }
    }
}
