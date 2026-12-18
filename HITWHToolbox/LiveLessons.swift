import SwiftUI
import Vision
import PhotosUI
import WebKit

struct ActiveLesson: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let avatar: URL?

    init?(_ row: RainJSON) {
        id = row.text("lessonId").isEmpty ? row.text("lesson_id") : row.text("lessonId")
        guard !id.isEmpty && id != "0" else { return nil }
        let course = row.text("courseName").isEmpty ? row.text("course_name") : row.text("courseName")
        let classroom = row.text("classroomName").isEmpty ? row.text("classroom_name") : row.text("classroomName")
        let raw = row.text("teacherAvatar").isEmpty ? row.text("teacher_avatar") : row.text("teacherAvatar")
        title = course.isEmpty ? (classroom.isEmpty ? "课堂" : classroom) : course
        subtitle = classroom == title ? "" : classroom
        avatar = RainCourse.avatarURL(raw)
    }
}

struct LiveLessonList: View {
    let api: RainAPI
    let login: () -> Void
    let official: () -> Void
    let paused: Bool
    @Environment(\.scenePhase) private var phase
    @State private var lessons: [ActiveLesson] = []
    @State private var failure: String?
    @State private var needsLogin = false
    @State private var retryDelay = 0
    @State private var loaded = false
    @State private var refresh = UUID()
    var body: some View {
        List {
            if !loaded {
                ProgressView("正在查询课堂")
            } else if let failure {
                ContentUnavailableView {
                    Label(needsLogin ? "重新连接课堂" : "暂时无法获取课堂",
                          systemImage: needsLogin ? "person.crop.circle.badge.exclamationmark" : "wifi.exclamationmark")
                } description: {
                    Text(failure)
                    if retryDelay > 0 { Text("将在 \(retryDelay) 秒后自动重试。") }
                } actions: {
                    if needsLogin {
                        Button("手机号登录", action: login).buttonStyle(.borderedProminent)
                        Button("使用雨课堂官网登录", action: official).buttonStyle(.bordered)
                    }
                    Button("重新查询") { refresh = UUID() }.buttonStyle(.borderless)
                }
            } else if lessons.isEmpty {
                ContentUnavailableView {
                    Label("现在没有正在上的课", systemImage: "person.2.wave.2")
                } description: {
                    Text("老师开始上课后，课堂会出现在这里。每 3 秒自动刷新。")
                } actions: {
                    Button("再检查一次") { refresh = UUID() }.buttonStyle(.bordered)
                }
            }
            if !lessons.isEmpty {
                Section("正在上课 · 每 3 秒自动刷新") {
                    ForEach(lessons) { lesson in
                        NavigationLink {
                            LiveRoom(api: api, lesson: lesson)
                        } label: {
                            HStack(spacing: 12) {
                                RainAvatar(name: lesson.title, id: lesson.id, url: lesson.avatar)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(lesson.title).font(.headline)
                                    if !lesson.subtitle.isEmpty { Text(lesson.subtitle).font(.subheadline).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                Image(systemName: "waveform").foregroundStyle(.green)
                            }.padding(.vertical, 6)
                        }
                    }
                }
            }
        }
        .task(id: paused || phase != .active ? nil : refresh) {
            guard !paused, phase == .active else { return }
            let reader = LiveWebReader()
            loaded = !lessons.isEmpty
            failure = nil
            retryDelay = 0
            while !Task.isCancelled {
                do {
                    let rows = try await api.activeLessons(webRequest: reader.fetch)
                    try Task.checkCancellation()
                    var seen = Set<String>()
                    lessons = rows.compactMap(ActiveLesson.init).filter { seen.insert($0.id).inserted }
                    failure = nil
                    needsLogin = false
                    retryDelay = 0
                } catch {
                    guard !Task.isCancelled else { return }
                    lessons = []
                    failure = error.toolboxMessage
                    switch error {
                    case RainError.signIn, RainError.liveAccess:
                        needsLogin = true
                        retryDelay = 0
                    case let urlError as URLError where [.notConnectedToInternet, .networkConnectionLost, .timedOut,
                                                        .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(urlError.code):
                        needsLogin = false
                        retryDelay = min(30, max(3, retryDelay * 2))
                    default:
                        needsLogin = false
                        retryDelay = 0
                    }
                }
                loaded = true
                if failure != nil && retryDelay == 0 { return }
                try? await Task.sleep(for: .seconds(max(3, retryDelay)))
            }
        }
    }
}

private struct ClassroomEvent: Identifiable {
    let id = UUID()
    let title: String
    let page: Int
    let presentation: String
    let time: Date
}

struct LiveResponse {
    var selected: Set<String> = []
    var blanks: [Int: String] = [:]
    var text = ""

    static func count(_ question: RainJSON) -> Int {
        min(100, max(1, (question["blanks"] as? [Any])?.count ?? Int(question.text("blanks")) ?? 1))
    }

    mutating func toggle(_ key: String, type: String) {
        if type == "1" { selected = [key] }
        else if !selected.insert(key).inserted { selected.remove(key) }
    }

    func result(_ question: RainJSON) -> Any? {
        if !question.rows("options").isEmpty {
            let keys = question.rows("options").map { $0.text("key") }.filter { selected.contains($0) }
            return keys.isEmpty ? nil : keys
        }
        if question.text("problemType") == "4" {
            let values = (0..<Self.count(question)).map { blanks[$0] ?? "" }
            return values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ? values : nil
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return ["content": text, "pics": [["pic": "", "thumb": ""]], "videos": []] as RainJSON
    }
}

private struct LiveRoom: View {
    let api: RainAPI
    let lesson: ActiveLesson
    @Environment(\.scenePhase) private var phase
    @State private var scheduled: [String: Date] = [:]
    @State private var attemptedEntry = false
    @State private var socket: URLSessionWebSocketTask?
    @State private var connection: Task<Void, Never>?
    @State private var bearer = ""
    @State private var slides: [RainJSON] = []
    @State private var presentation = ""
    @State private var currentProblem = ""
    @State private var teacher = 0
    @State private var page = 0
    @State private var follow = true
    @State private var status = "选择进入课堂的方式"
    @State private var events: [ClassroomEvent] = []
    @State private var published: [String:RainJSON] = [:]
    @State private var deadlines: [String:Date] = [:]
    @State private var attempted: Set<String> = []
    @State private var clock = Date()
    @State private var answers: [String: LiveResponse] = [:]
    @State private var sent: Set<String> = []
    @State private var sending: Set<String> = []
    @State private var photo: PhotosPickerItem?
    @State private var camera = false
    @State private var busy = false
    @State private var timeline = false
    @State private var scanOnly = false
    @State private var disconnected = false
    @State private var finished = false
    @State private var connected = false
    @State private var expanded = false
    @State private var lastMessage: String?
    @State private var pendingAlert: String?
    @State private var generation = UUID()

    private var lessonID: String { lesson.id }
    private var slide: RainJSON { slides.indices.contains(page) ? slides[page] : [:] }
    private var questions: [Int] { slides.indices.filter { !slides[$0].object("problem").text("problemId").isEmpty } }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                HStack {
                    Circle().fill(connected ? Color.green : .secondary).frame(width: 8, height: 8)
                    Text(status).font(.subheadline)
                    Spacer()
                    if busy && socket == nil { ProgressView() }
                }.id("stage")
                if let lastMessage { Text(lastMessage).font(.callout).foregroundStyle(.secondary) }
                if socket == nil && !finished { gate }
                if !slides.isEmpty {
                    stage
                    questionList
                    question(slide.object("problem"))
                } else if socket != nil {
                    ContentUnavailableView("等待老师开始放映", systemImage: "rectangle.on.rectangle")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: page) {
                proxy.scrollTo("stage", anchor: .top)
            }
        }
        .navigationTitle(lesson.title).navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("时间线", systemImage: "clock.arrow.circlepath") { timeline = true } }
        .sheet(isPresented: $timeline) { eventList }
        .task {
            if !attemptedEntry, !busy, !finished, !Task.isCancelled {
                attemptedEntry = true
                enter(nil)
            }
            while !Task.isCancelled {
                clock = .now
                if connected && !finished && phase == .active {
                    for (id, time) in scheduled where clock >= time {
                        scheduled[id] = nil
                        guard !Task.isCancelled, deadlines[id].map({ $0 > clock }) ?? true,
                              let q = slides.map({ $0.object("problem") }).first(where: { $0.text("problemId") == id }) else { continue }
                        attempted.insert(id)
                        await submit(q, expired:false)
                    }
                    for (id, limit) in deadlines where clock >= limit && !attempted.contains(id) && !sent.contains(id) && !sending.contains(id) {
                        attempted.insert(id)
                        if let q = slides.map({ $0.object("problem") }).first(where: { $0.text("problemId") == id }),
                           answers[id]?.result(q) != nil {
                            await submit(q, expired: true)
                        }
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onDisappear {
            generation = UUID()
            scheduled.removeAll()
            connection?.cancel()
            socket?.cancel(with: .goingAway, reason: nil)
            socket = nil
            connected = false
            busy = false
            bearer = ""
        }
        .onChange(of: photo) { _, value in
            guard let value else { return }
            Task {
                defer { photo = nil }
                guard let data = try? await value.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    status = "图片读取失败，请重新选择。"
                    return
                }
                scan(image)
            }
        }
        .sheet(isPresented: $camera) {
            ClassroomCamera { image in
                camera = false
                if let image { scan(image) }
            }.ignoresSafeArea()
        }
        .alert("课堂通知", isPresented: Binding(get: { pendingAlert != nil }, set: { if !$0 { pendingAlert = nil } })) {
            Button("知道了", role: .cancel) { pendingAlert = nil }
        } message: { Text(pendingAlert ?? "") }
    }

    private var gate: some View {
        Section(scanOnly ? "请扫描老师屏幕上的最新二维码" : "进入课堂") {
            if !scanOnly {
                Button(disconnected ? "重连" : "直接进课堂", systemImage: "arrow.right.circle") { enter(nil) }
            }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("拍二维码签到", systemImage: "qrcode.viewfinder") { camera = true }
            }
            PhotosPicker(selection: $photo, matching: .images) {
                Label("从相册选择签到码", systemImage: "photo")
            }
            if scanOnly { Text("动态签到必须通过当前课堂验票。也可使用雨课堂官方客户端扫码。").font(.footnote) }
        }.disabled(busy)
    }

    private var stage: some View {
        Section {
            HStack {
                Text("第 \(page + 1) / \(slides.count) 页 · 老师在第 \(teacher + 1) 页").font(.footnote)
                Spacer()
                Button(follow ? "跟随老师" : "回到老师") {
                    follow = true
                    page = min(teacher, slides.count - 1)
                }.buttonStyle(.borderless).disabled(follow)
            }
            let raw = slide.text("coverAlt").isEmpty ? slide.text("cover") : slide.text("coverAlt")
            if let url = RainQuestion.imageURL(raw, base: RainAPI.origin) {
                RainSlideImage(api: api, url: url, page: page + 1, showPage: false).id(url)
            } else { Text("这一页没有图片").foregroundStyle(.secondary) }
            HStack {
                Button("上一页") { follow = false; page -= 1 }.disabled(page <= 0)
                Spacer()
                Button("时间线") { timeline = true }
                Spacer()
                Button("下一页") { follow = false; page += 1 }.disabled(page + 1 >= slides.count)
            }.buttonStyle(.borderless)
        }
    }

    private var eventList: some View {
        NavigationStack {
            List {
                if events.isEmpty { Text("还没有课堂事件").foregroundStyle(.secondary) }
                ForEach(events.sorted { $0.time > $1.time }) { event in
                    Button {
                        follow = false
                        page = event.page
                        timeline = false
                    } label: {
                        HStack {
                            Text(event.time.formatted(date: .omitted, time: .standard)).font(.footnote.monospacedDigit())
                            Text(event.title)
                            Spacer()
                            if slides.indices.contains(event.page) && event.presentation == presentation {
                                Text("第 \(event.page + 1) 页").font(.footnote)
                            }
                        }
                    }.disabled(!slides.indices.contains(event.page) || event.presentation != presentation)
                }
            }
            .navigationTitle("课堂时间线").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { timeline = false } }
        }
    }

    private func tag(_ id: String) -> String {
        if sent.contains(id) { return "已交" }
        if published[id] == nil { return "未发布" }
        if let limit = deadlines[id], clock >= limit { return "已截止" }
        return "可作答"
    }

    private var questionList: some View {
        let ids = questions.map { slides[$0].object("problem").text("problemId") }
        let released = ids.filter { published[$0] != nil }.count
        let submitted = ids.filter { sent.contains($0) }.count
        return Section {
            DisclosureGroup(isExpanded: $expanded) {
                if ids.isEmpty { Text("这份课件里没有题目").foregroundStyle(.secondary) }
                ForEach(questions, id: \.self) { index in
                    let q = slides[index].object("problem")
                    Button {
                        follow = false
                        page = index
                        expanded = false
                    } label: {
                        HStack {
                            Text("第 \(index + 1) 页 · " + Self.questionName(q))
                            Spacer()
                            Text(tag(q.text("problemId"))).font(.footnote)
                        }
                    }.buttonStyle(.borderless)
                }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text("题目一览").font(.headline)
                    Text("共 \(ids.count) 道 · 已发 \(released) · 未发 \(ids.count - released) · 已交 \(submitted)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private static func questionName(_ q: RainJSON) -> String {
        let names = ["1": "单选", "2": "多选", "3": "投票", "4": "填空", "5": "主观题"]
        let score = q.text("score")
        return (names[q.text("problemType")] ?? "随堂题") + (score.isEmpty ? "" : " · \(score) 分")
    }

    @ViewBuilder private func question(_ q: RainJSON) -> some View {
        let id = q.text("problemId")
        let locked = !connected || finished || sent.contains(id) || sending.contains(id)
        if !id.isEmpty {
            Section(Self.questionName(q)) {
                if !q.text("body").isEmpty { RainQuestionHTML(html: q.text("body"), base: RainAPI.origin).id(id) }
                if published[id] == nil { Text("可先填写答案。老师发题后，已填好的答案将在 10 秒后自动提交，可取消。").font(.footnote).foregroundStyle(.secondary) }
                if let time = scheduled[id] {
                    Button("取消自动提交（\(max(0, Int(ceil(time.timeIntervalSince(clock))))) 秒）") {
                        scheduled[id] = nil
                        attempted.insert(id)
                        lastMessage = "已取消自动提交，请手动交答案。"
                    }.buttonStyle(.borderless)
                }
                else if let end = deadlines[id], !sent.contains(id) {
                    Text(clock < end ? "剩余 \(Int(ceil(end.timeIntervalSince(clock)))) 秒" : "已超时，可尝试补交")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Group {
                    if !q.rows("options").isEmpty {
                        ForEach(q.rows("options").indices, id: \.self) { i in
                            let opt = q.rows("options")[i]
                            let key = opt.text("key")
                            let active = answers[id]?.selected.contains(key) == true
                            Button {
                                answers[id, default: LiveResponse()].toggle(key, type: q.text("problemType"))
                            } label: {
                                HStack {
                                    Label(key, systemImage: active ? "checkmark.circle.fill" : "circle")
                                    if !opt.text("value").isEmpty {
                                        RainQuestionHTML(html: opt.text("value"), base: RainAPI.origin).allowsHitTesting(false)
                                    }
                                }.contentShape(Rectangle())
                            }
                        }
                    } else if q.text("problemType") == "4" {
                        ForEach(0..<LiveResponse.count(q), id: \.self) { i in
                            TextField("第 \(i + 1) 空", text: Binding(
                                get: { answers[id]?.blanks[i] ?? "" },
                                set: { answers[id, default: LiveResponse()].blanks[i] = $0 }
                            ))
                        }
                    } else {
                        TextField("填写文字答案", text: Binding(
                            get: { answers[id]?.text ?? "" },
                            set: { answers[id, default: LiveResponse()].text = $0 }
                        ), axis: .vertical).lineLimit(3...10)
                    }
                }.disabled(locked)
                let expired = (deadlines[id] ?? .distantFuture) <= clock
                Button(sent.contains(id) ? "已提交" : sending.contains(id) ? "正在提交…" : expired ? "补交答案" : "交答案") {
                    Task { await submit(q, expired: expired) }
                }.buttonStyle(.borderless).disabled(locked || published[id] == nil || answers[id]?.result(q) == nil)
            }
        }
    }

    private func scan(_ image: UIImage) {
        guard let cg = image.cgImage else { status = "图片无法读取"; return }
        let request = VNDetectBarcodesRequest(); request.symbologies = [.qr]
        do {
            try VNImageRequestHandler(cgImage: cg).perform([request])
            guard let code = request.results?.first?.payloadStringValue else { throw LessonIssue("没有识别到二维码") }
            enter(code)
        } catch { status = error.toolboxMessage }
    }
    private func enter(_ code: String?) {
        guard !busy && !finished && (!scanOnly || code != nil) else { return }
        let current = UUID()
        generation = current
        busy = true
        status = code == nil ? "正在连接课堂" : "正在验证二维码"
        connection = Task {
            defer {
                if generation == current {
                    busy = false
                    connected = false
                    socket?.cancel(with: .goingAway, reason: nil)
                    socket = nil
                    bearer = ""
                }
            }
            do {
                guard let account = await api.draftNamespace() else { throw RainError.signIn }
                let key = account + "." + lessonID
                var checkin: RainJSON = ["source":21,"lessonId":lessonID,"joinIfNotIn":true]
                if let code {
                    let scan = try await api.request("/api/v3/app/scan", body: ["url": code])
                    let target = scan.object("data").text("value")
                    let scannedID = target.isEmpty ? scan.text("value") : target
                    guard scan.text("code") == "0", scannedID == lessonID else {
                        throw LessonIssue(scan.text("code") == "51203" ? "二维码已过期，请重新拍摄。" : "请使用当前课堂的有效签到码。")
                    }
                    let verified = try await api.request("/api/v3/app/qr-code/verify",body:[
                        "qrContent":code,"qrTime":Int64(Date().timeIntervalSince1970 * 1000)])
                    let ticket = verified.object("data").text("ticket")
                    guard verified.text("code") == "0", !ticket.isEmpty else {
                        throw LessonIssue("验票未通过，请重新扫描老师屏幕上的最新二维码。")
                    }
                    checkin["ticket"] = ticket
                }
                try Task.checkCancellation()
                guard generation == current, await api.draftNamespace() == account else { throw RainError.signIn }
                let result: RainJSON
                if code == nil, let cached = api.liveCredentials[key] {
                    result = cached
                } else {
                    result = try await api.request("/api/v3/lesson/checkin", body: checkin)
                }
                try Task.checkCancellation()
                let data = result.object("data")
                let token = data.text("lessonToken").isEmpty ? data.text("lesson_token") : data.text("lessonToken")
                bearer = result.text("classAuthorization")
                if ["50070", "51203"].contains(result.text("code")) {
                    guard generation == current, !Task.isCancelled else { return }
                    api.liveCredentials[key] = nil
                    scanOnly = true
                    status = "请扫描老师屏幕上的最新动态二维码"
                    return
                }
                guard result.text("code") == "0", !token.isEmpty, !bearer.isEmpty else {
                    throw LessonIssue(AssessmentFailure.note(result, fallback: "未能进入课堂，请确认老师已开始上课。"))
                }
                guard await api.draftNamespace() == account else { throw RainError.signIn }
                api.liveCredentials[key] = result
                let ws = await api.classroomSocket()
                try Task.checkCancellation()
                socket = ws
                ws.resume()
                let hello = try Self.hello(token: token, lessonID: lessonID)
                try await ws.send(.string(hello))
                status = "等待课堂响应"
                while !Task.isCancelled {
                    let msg = try await ws.receive()
                    try Task.checkCancellation()
                    let bytes: Data
                    switch msg {
                    case .data(let d): bytes = d
                    case .string(let s): bytes = Data(s.utf8)
                    @unknown default: continue
                    }
                    guard let event = try? JSONSerialization.jsonObject(with: bytes) as? RainJSON else { continue }
                    if event.text("op") == "hello" {
                        let message = event.text("message").lowercased()
                        if ["401", "403"].contains(event.text("code")) || ["auth", "token", "过期", "登录"].contains(where: message.contains) {
                            api.liveCredentials.removeValue(forKey: key)
                            throw LessonIssue("课堂凭据已失效，请重新进入课堂。")
                        }
                        connected = true
                        disconnected = false
                        scanOnly = false
                        status = "已连接，等待老师放映"
                    }
                    try await handle(event)
                    if finished {
                        api.liveCredentials.removeValue(forKey: key)
                        return
                    }
                }
            } catch {
                guard !Task.isCancelled, current == generation else { return }
                disconnected = socket != nil
                if disconnected, let account = await api.draftNamespace() {
                    api.liveCredentials.removeValue(forKey: account + "." + lessonID)
                }
                status = (disconnected ? "课堂连接已断开，可点重连。" : "") + error.toolboxMessage
            }
        }
    }

    private static func hello(token: String, lessonID: String) throws -> String {
        let part = token.split(separator: ".").dropFirst().first.map(String.init) ?? ""
        let base = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let payload = Data(base64Encoded: base + String(repeating: "=", count: (4 - base.count % 4) % 4)) ?? Data()
        let claims = (try? JSONSerialization.jsonObject(with: payload) as? RainJSON) ?? [:]
        let hello: RainJSON = ["op": "hello", "userid": Int64(claims.text("userId")) ?? 0,
                               "role": "student", "auth": token, "lessonid": lessonID]
        return String(decoding: try JSONSerialization.data(withJSONObject: hello), as: UTF8.self)
    }

    private func submit(_ q: RainJSON, expired: Bool) async {
        let id = q.text("problemId")
        guard !Task.isCancelled, connected, !finished, !sent.contains(id), !sending.contains(id),
              let result = answers[id]?.result(q), let release = published[id], !bearer.isEmpty else { return }
        scheduled[id] = nil
        sending.insert(id)
        defer { sending.remove(id) }
        var body: RainJSON = ["problemId": id, "dt": release["dt"] ?? q["dt"] ?? 0,
                              "problemType": Int(q.text("problemType")) ?? 0, "result": result]
        let path = expired ? "/api/v3/lesson/problem/retry" : "/api/v3/lesson/problem/answer"
        if expired {
            body["retry_times"] = NSNull()
            body = ["problems": [body]]
        }
        do {
            let reply = try await api.request(path, body: body, lessonBearer: bearer)
            let code = reply.text("code")
            guard code == "0" || code == "50028" else {
                throw LessonIssue(AssessmentFailure.note(reply, fallback: "提交失败，请核对课堂状态。"))
            }
            sent.insert(id)
            lastMessage = code == "50028" ? "这道题已经交过。" : expired ? "补交成功" : "答案已提交"
        } catch { lastMessage = error.toolboxMessage }
    }

    private func handle(_ event: RainJSON) async throws {
        let op = event.text("op").lowercased()
        if op == "lessonfinished" || event.text("message").lowercased() == "lesson finished" {
            record(event)
            finished = true
            status = "已下课"
            return
        }
        let history = event.rows("timeline")
        let previousSlide = history.last { $0.text("type") == "slide" } ?? [:]
        let slideEvent = event.object("slide")
        let p = [event.text("presentation"), event.text("pres"), previousSlide.text("pres")].first { !$0.isEmpty }
        if let p, p != presentation, ["hello","showpresentation"].contains(op) {
            let json = try await api.request("/api/v3/lesson/presentation/fetch", query: [.init(name:"presentation_id",value:p)], lessonBearer: bearer)
            guard let newSlides = json.object("data")["slides"] as? [RainJSON] else { throw RainError.response }
            try Task.checkCancellation()
            scheduled.removeAll()
            deadlines.removeAll()
            published.removeAll()
            answers.removeAll()
            attempted.removeAll()
            sent.removeAll()
            slides = newSlides
            presentation = p
            teacher = 0
            page = 0
            follow = true
        }
        if let n = [slideEvent.text("si"), event.text("si"), event.text("slideindex"), previousSlide.text("si")].compactMap(Int.init).first {
            teacher = min(max(0, n - 1), max(0, slides.count - 1))
            if follow { page = teacher }
        }
        for e in history { record(e) }
        let selected = event.object("problem").isEmpty ? event : event.object("problem")
        let problemID = selected.text("prob").isEmpty ? selected.text("problemId") : selected.text("prob")
        let fresh = published[problemID] == nil
        record(event)
        if fresh, ["unlockproblem","problem"].contains(op), published[problemID] != nil,
           let q = slides.map({ $0.object("problem") }).first(where:{ $0.text("problemId") == problemID }),
           answers[problemID]?.result(q) != nil, !sent.contains(problemID) {
            scheduled[problemID] = Date().addingTimeInterval(10)
        }
        let notices = event.rows("notifications")
        if op == "location_checkin_need_sign" || notices.contains(where: { $0.text("code") == "location_checkin_need_sign" }) {
            pendingAlert = "老师发起了位置签到，请到雨课堂官方客户端操作。"
        } else if notices.contains(where: { $0.text("code").contains("dynamic_qr") }) {
            pendingAlert = "老师发起了二维码签到，请使用雨课堂官方客户端扫码。"
        } else if op == "showfinished" {
            status = "老师结束了放映"
        } else if op == "unlockproblem" {
            lastMessage = "老师发了一道随堂题"
        } else if !slides.isEmpty { status = "课堂已连接" }
    }
    private func record(_ e: RainJSON) {
        let op = e.text("op").isEmpty ? e.text("type") : e.text("op")
        let problem = e.object("problem").isEmpty ? e : e.object("problem")
        let id = [problem.text("prob"),problem.text("problemId")].first { !$0.isEmpty } ?? ""
        var destination = Int(e.object("slide").text("si")) ?? Int(e.text("si"))
        if ["unlockproblem", "problem"].contains(op), !id.isEmpty, e.text("pres").isEmpty || e.text("pres") == presentation {
            if op == "problem", published[id] != nil { return }
            currentProblem = id
            published[id] = problem
            if published[id]?["dt"] == nil { published[id]?["dt"] = e["dt"] }
            if let index = slides.firstIndex(where: { $0.object("problem").text("problemId") == id }) {
                destination = index + 1
                if op == "unlockproblem", follow { page = index }
            }
            if let limit = Double(problem.text("limit")), limit.isFinite, limit > 0, limit < 31_536_000 {
                deadlines[id] = (problem.timestamp("dt") ?? e.timestamp("dt") ?? .now).addingTimeInterval(limit)
            } else { deadlines.removeValue(forKey: id) }
        } else if op == "extendtime" {
            let target = id.isEmpty ? currentProblem : id
            if let extra = Double(problem.text("extend")), extra.isFinite, extra > 0, let old = deadlines[target] {
                deadlines[target] = old.addingTimeInterval(extra); attempted.remove(target)
            }
        }
        let targetPage = destination.map { max(0, $0 - 1) } ?? teacher
        let timestamp = problem.timestamp("dt") ?? e.timestamp("dt") ?? .now
        func append(_ title: String) {
            guard !events.contains(where: { $0.time == timestamp && $0.title == title && $0.page == targetPage }) else { return }
            let source = e.text("pres").isEmpty ? presentation : e.text("pres")
            events.append(.init(title: title, page: targetPage, presentation: source, time: timestamp))
        }
        if op == "notification" {
            for notice in e.rows("notifications") where !notice.text("content").isEmpty {
                lastMessage = notice.text("content")
                append(notice.text("content"))
            }
        } else if let title = ["hello":"进入课堂","slide":"老师翻页","slidenav":"老师翻页","showpresentation":"开始放映","unlockproblem":"发布题目","problem":"发布题目","extendtime":"老师延长了答题时间","lessonfinished":"已下课","showfinished":"老师结束了放映","location_checkin_need_sign":"位置签到"][op] {
            append(title)
        } else if e.object("event").text("code") == "RANDOM_PICK" || e.text("code") == "RANDOM_PICK" {
            let title = e.object("event").text("title")
            let text = title.isEmpty ? "随机点名" : "随机点名 · " + title
            append(text)
            if op == "callpaused" { pendingAlert = text }
        }
    }
}
private struct LessonIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
struct ClassroomCamera: UIViewControllerRepresentable {
    let completion: (UIImage?) -> Void
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let completion: (UIImage?) -> Void
        init(_ completion: @escaping (UIImage?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey:Any]) { completion(info[.originalImage] as? UIImage) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController { let picker = UIImagePickerController(); picker.sourceType = .camera; picker.delegate = context.coordinator; return picker }
    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
}

// Only used for a read-only check after the account endpoint accepts the session.
// The host page is local and never loads the official site's scripts or HTML.
@MainActor
private final class LiveWebReader {
    private var page: WKWebView?

    func fetch() async throws -> RainJSON {
        let web: WKWebView
        if let page, !page.isLoading, page.url?.host == RainAPI.origin.host {
            web = page
        } else {
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .default()
            web = WKWebView(frame: .zero, configuration: configuration)
            let base = RainAPI.origin.appendingPathComponent("")
            web.loadHTMLString("""
                <!doctype html><meta charset="utf-8">
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; connect-src 'self'">
                """, baseURL: base)
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(40))
                if !web.isLoading && web.url?.host == base.host { break }
            }
            guard !web.isLoading, web.url?.scheme == "https", web.url?.host == base.host else {
                web.stopLoading()
                throw URLError(.timedOut)
            }
            page = web
        }
        try Task.checkCancellation()
        var finished = false
        defer { if !finished { page = nil; web.stopLoading() } }
        let reply = try await web.callAsyncJavaScript(#"""
            if (location.origin !== origin) return {status: 0};
            const headers = {'Content-Type':'application/json','xtbz':'ykt','x-client':'app'};
            const csrf = document.cookie.match(/(?:^|;\s*)csrftoken=([^;]+)/);
            if (csrf) headers['X-CSRFToken'] = csrf[1];
            const controller = new AbortController();
            const timer = setTimeout(() => controller.abort(), 15000);
            try {
                const r = await fetch(path, {method:'GET', mode:'same-origin', credentials:'same-origin',
                    cache:'no-store', headers, signal:controller.signal});
                if (r.redirected && new URL(r.url).pathname.includes('login')) return {status:401};
                return {status:r.status, body:await r.text()};
            } catch (e) {
                return {status:e.name === 'AbortError' ? -1 : 0};
            } finally {
                clearTimeout(timer);
            }
            """#, arguments: ["path": RainAPI.activePath, "origin": RainAPI.origin.absoluteString],
            in: nil, contentWorld: .defaultClient)
        try Task.checkCancellation()
        guard let result = reply as? RainJSON, let status = result["status"] as? Int else { throw RainError.response }
        if status == -1 { throw URLError(.timedOut) }
        if status == 401 || status == 403 { throw RainError.signIn }
        guard (200...299).contains(status), let body = result["body"] as? String,
              let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? RainJSON else {
            throw RainError.response
        }
        finished = true
        return json
    }
}
