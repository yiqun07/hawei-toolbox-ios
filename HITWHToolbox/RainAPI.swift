import CryptoKit
import Foundation
import WebKit

typealias RainJSON = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func text(_ key: String) -> String {
        if let string = self[key] as? String { return string }
        return (self[key] as? NSNumber)?.stringValue ?? ""
    }

    func object(_ key: String) -> RainJSON { self[key] as? RainJSON ?? [:] }
    func rows(_ key: String) -> [RainJSON] { self[key] as? [RainJSON] ?? [] }
    func timestamp(_ key: String) -> Date? {
        guard let value = Double(text(key)), value.isFinite, value > 0 else { return nil }
        return Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
    }
}

enum CommunityHost {
    static let root = URL(string: "https://jumaoqaq.cn/")!

    static func api(_ path: String) -> URL? {
        guard path.hasPrefix("/api/"), let url = URL(string: path, relativeTo: root)?.absoluteURL,
              url.scheme == "https", url.host == root.host, url.user == nil, url.password == nil,
              url.port == nil, url.fragment == nil, url.path.hasPrefix("/api/"),
              let raw = path.split(separator: "?", maxSplits: 1).first?.removingPercentEncoding,
              !raw.contains("\\"), !raw.split(separator: "/").contains("..") else { return nil }
        return url
    }

    // Only carry over the path of an old photo. Never contact the previous origin.
    static func photo(_ value: String) -> URL? {
        guard !value.isEmpty, !value.hasPrefix("//"),
              var parts = URLComponents(string: value),
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443 else { return nil }
        if let host = parts.host {
            guard parts.scheme == "https" else { return nil }
            if host.lowercased() == "teacher-rating-api.pages.dev" {
                guard parts.path.hasPrefix("/api/life/") else { return nil }
                parts.host = root.host
            } else if host.lowercased() != root.host { return nil }
        } else if parts.scheme != nil { return nil }
        guard !parts.path.contains("\\"), !parts.path.split(separator: "/").contains(".."),
              let url = parts.url(relativeTo: root)?.absoluteURL,
              url.host == root.host, url.scheme == "https" else { return nil }
        return url
    }

    static func loginName(_ value: String) -> String {
        schoolEmail(value) ?? value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func schoolEmail(_ value: String) -> String? {
        let domain = "stu.hit.edu.cn"
        let parts = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 1 || (parts.count == 2 && parts[1] == domain),
              let number = parts.first, number.utf8.count == 10,
              number.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return [String(number), domain].joined(separator: "@")
    }
}

struct RainCourse: Identifiable, Hashable {
    let id: String
    let sku: String
    let title: String
    let teacher: String
    let classroom: String
    let avatar: URL?
    let teacherID: String

    init?(_ row: RainJSON) {
        id = row.text("classroom_id").isEmpty ? row.text("id") : row.text("classroom_id")
        sku = row.text("course_id").isEmpty ? row.text("sku_id") : row.text("course_id")
        title = row.text("course_name").isEmpty ? row.text("name") : row.text("course_name")
        let instructor = row.object("teacher")
        teacher = instructor.text("name").isEmpty ? row.text("teacher_name") : instructor.text("name")
        teacherID = instructor.text("user_id")
        avatar = RainCourse.avatarURL(instructor.text("avatar"))
        classroom = row.text("classroom_name")
        guard !id.isEmpty, !title.isEmpty else { return nil }
    }
}

extension RainCourse {
    static func avatarURL(_ raw: String) -> URL? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.lowercased().contains("defaultuser"), !name.lowercased().contains("default_avatar") else { return nil }
        let url = name.hasPrefix("//") ? "https:" + name : name.replacingOccurrences(of: "^http://", with: "https://", options: .regularExpression)
        guard let link = URL(string: url), link.scheme == "https", link.host != nil else { return nil }
        return link
    }
}

struct RainTask: Identifiable, Hashable {
    enum Kind: String, CaseIterable {
        case assignment = "作业"
        case quiz = "试卷"
        case exam = "考试"
        case lesson = "课堂"

        init?(leafType: String) {
            switch leafType {
            case "5": self = .exam
            case "6": self = .assignment
            case "8": self = .lesson
            case "9", "15": self = .quiz
            default: return nil
            }
        }
    }

    let itemID: String
    let classroomID: String
    let title: String
    let course: String
    let kind: Kind
    var deadline: Date?
    var completed: Bool
    let directExam: Bool
    let starts: Date?
    var id: String { "\(classroomID):\(kind.rawValue):\(itemID)" }

    init?(leaf row: RainJSON, course: RainCourse) {
        guard let kind = Kind(leafType: row.text("leaf_type")) else { return nil }
        self.kind = kind
        itemID = row.text("id")
        classroomID = course.id
        title = row.text("name")
        self.course = course.title
        deadline = row.timestamp("score_deadline")
        completed = Self.submitted(row)
        directExam = false
        starts = row.timestamp("start_time")
        guard !itemID.isEmpty, !title.isEmpty else { return nil }
    }

    init?(upcoming row: RainJSON) {
        itemID = row.text("id")
        classroomID = row.text("classroom_id")
        title = row.text("title")
        course = row.text("classroom_name")
        kind = .exam
        deadline = row.timestamp("end_time")
        completed = Self.submitted(row)
        directExam = true
        starts = row.timestamp("start_time")
        guard !itemID.isEmpty, !classroomID.isEmpty, !title.isEmpty else { return nil }
    }

    static func submitted(_ row: RainJSON) -> Bool {
        func hasTime(_ value: String) -> Bool {
            if let number = Double(value) { return number > 0 }
            return !["", "null", "false"].contains(value.lowercased())
        }
        if ["is_assessed", "is_submitted", "submitted", "is_submit", "is_finish"].contains(where: {
            ["true", "yes", "1", "已提交", "已交卷"].contains(row.text($0).lowercased())
        }) || hasTime(row.text("submit_time")) { return true }
        let problems = row.rows("problems")
        return !problems.isEmpty && problems.allSatisfy { problem in
            let user = problem.object("user")
            if hasTime(user.text("submit_time")) { return true }
            if let answers = user["my_answers"] as? [Any], !answers.isEmpty { return true }
            let answer = user.object("answer")
            return !answer.text("content").isEmpty || !((answer["pics"] as? [Any]) ?? []).isEmpty
        }
    }

    func pending(at now: Date) -> Bool { !completed && (deadline ?? .distantFuture) > now }
    var completedLabel: String { kind == .assignment ? "已提交" : "已交卷" }
    var isUpcoming: Bool { deadline.map { $0 > .now } ?? false }
}

struct RainChapter: Identifiable {
    let id: Int
    let title: String
    let tasks: [RainTask]
}

enum RainCatalog {
    static func expired(_ json: RainJSON) -> Bool {
        json.text("op") == "web_redirect" || ["401","401002"].contains(json.text("errcode"))
            || ["401","403","50000","401002"].contains(json.text("code"))
    }
    static func rows(_ json: RainJSON) -> [RainJSON]? {
        if let array = json["data"] as? [RainJSON] { return array }
        let data = json.object("data")
        let list = data["list"] as? [RainJSON]
        if let list, !list.isEmpty { return list }
        return (data["classrooms"] as? [RainJSON]) ?? list
    }
    static func chapters(_ rows: [RainJSON], course: RainCourse) -> [RainChapter] {
        var seen = Set<String>()
        func collect(_ row: RainJSON, depth: Int) -> [RainTask] {
            guard depth < 20 else { return [] }
            if let task = RainTask(leaf:row,course:course), seen.insert(task.id).inserted { return [task] }
            return ["section_leaf_list","leaf_list"].flatMap { key in
                row.rows(key).flatMap { collect($0,depth:depth+1) }
            }
        }
        return rows.enumerated().map { index, row in
            RainChapter(id:index,title:row.text("name"),tasks:collect(row,depth:0))
        }
    }
}

struct RainLesson: Identifiable {
    let lessonIDs: [String]
    let title: String
    let date: Date?
    var id: String { lessonIDs[0] }

    init?(_ row: RainJSON) {
        guard ["2", "3", "14", "15"].contains(row.text("type")) else { return nil }
        var identifiers: [String] = []
        for key in ["courseware_id", "coursewareId", "lesson_id", "lessonId"] {
            let value = row.text(key)
            if !value.isEmpty, value != "0", value != "null", !identifiers.contains(value) { identifiers.append(value) }
        }
        guard !identifiers.isEmpty else { return nil }
        lessonIDs = identifiers
        title = ["title", "name", "lesson_name", "content"].map { row.text($0) }
            .first { !$0.isEmpty } ?? row.object("content").text("title")
        date = ["create_time", "begin_time", "start_time", "lesson_time", "dt"]
            .compactMap { row.timestamp($0) }.first
    }
}

enum RainError: LocalizedError {
    case signIn
    case liveAccess
    case response
    case slidesUnavailable
    case reminderDenied

    var errorDescription: String? {
        switch self {
        case .signIn: "雨课堂登录已失效，请重新登录。"
        case .liveAccess: "课程账号已登录，但实时课堂未接受当前登录状态。请重试，或用手机号重新登录。"
        case .response: "雨课堂返回的数据暂不可用，请稍后重试。"
        case .slidesUnavailable: "这节课暂无可读取的课件。"
        case .reminderDenied: "请在系统设置中允许哈威工具箱发送通知。"
        }
    }
}

private final class RainRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class RainAPI {
    var liveCredentials: [String:RainJSON] = [:]
    private(set) var profileName = ""
    private(set) var school = ""
    private var accountID: String?
    private var sessionKey: String?
    private var liveWebKey: String?
    nonisolated static let activePath = "/api/v3/classroom/on-lesson"

    deinit { network.invalidateAndCancel() }
    nonisolated static let origin = URL(string: "https://changjiang.yuketang.cn")!
    nonisolated static let website = origin.appendingPathComponent("web")
    private let cookies = WKWebsiteDataStore.default().httpCookieStore
    private let network: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 18
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        network = URLSession(configuration: config, delegate: RainRedirectPolicy(), delegateQueue: nil)
    }

    func signOut() async {
        RainHomeSnapshot.clear()
        liveCredentials.removeAll()
        profileName = ""
        school = ""
        accountID = nil
        sessionKey = nil
        liveWebKey = nil
        for cookie in await cookies.allCookies() where Self.isRainCookie(cookie) {
            await cookies.deleteCookie(cookie)
        }
    }

    func draftNamespace() async -> String? {
        let session = await cookies.allCookies().first {
            Self.isRainCookie($0) && ["sessionid", "session_id"].contains($0.name.lowercased())
                && ($0.expiresDate.map { $0 > .now } ?? true) && !$0.value.isEmpty
        }
        guard let session else { return nil }
        return SHA256.hash(data: Data(session.value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func syncProfile() async throws {
        guard let key = await draftNamespace() else { throw RainError.signIn }
        if sessionKey != key {
            liveWebKey = nil
            liveCredentials.removeAll()
            accountID = nil
            profileName = ""
            school = ""
        }
        sessionKey = key
        let json = try await request("/v/course_meta/user_info")
        let data = json.object("data")
        let profile = data.object("user_profile")
        guard await draftNamespace() == key else { throw RainError.signIn }
        if ["401", "403", "50000"].contains(json.text("code")) { throw RainError.signIn }
        guard !data.isEmpty else { throw RainError.response }
        profileName = profile.text("name").isEmpty ? profile.text("nickname") : profile.text("name")
        school = profile.text("school")
        let ids = [data.text("user_id"), data.text("userid"), profile.text("user_id"), profile.text("userid"), data.text("id"), profile.text("id")]
        if let id = ids.first(where: { !$0.isEmpty && $0 != "0" }) {
            accountID = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
            UserDefaults.standard.set(accountID, forKey: "rain.identity." + key)
        }
    }

    func reminderAccount() async -> String? {
        guard let key = await draftNamespace() else { return nil }
        if sessionKey == key, let accountID { return accountID }
        if let cached = UserDefaults.standard.string(forKey: "rain.identity." + key) { return cached }
        if sessionKey != key { try? await syncProfile() }
        return accountID ?? key
    }

    func authenticate(phone: String, code: String?, ticket: String, random: String) async throws {
        var fields: RainJSON = ["phoneNumber": phone, "email": "", "ticket": ticket, "rand": random]
        if let code {
            let storage = UserDefaults.standard
            let device = storage.string(forKey: "rain.device") ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            storage.set(device, forKey: "rain.device")
            fields["type"] = 3
            fields["password"] = ""
            fields["code"] = code
            fields["pushDeviceId"] = device
        }
        let path = code == nil ? "/api/v3/user/code/send" : "/api/v3/user/login/app"
        let json = try await request(path, body: fields)
        guard json.text("code") == "0" else {
            throw AssessmentFailure.message(AssessmentFailure.note(json, fallback: code == nil ? "验证码发送失败。" : "登录失败，请检查验证码。"))
        }
        if code != nil, await draftNamespace() == nil { throw RainError.signIn }
    }

    // A rejected classroom request is not sufficient evidence that the course session expired.
    func activeLessons(webRequest: (@MainActor () async throws -> RainJSON)? = nil) async throws -> [RainJSON] {
        guard let key = await draftNamespace() else { throw RainError.signIn }
        let useWeb = liveWebKey == key && webRequest != nil
        do {
            let json: RainJSON
            if useWeb, let webRequest {
                json = try await webRequest()
            } else {
                json = try await request(Self.activePath)
            }
            return try await checkedLessons(json, session: key)
        } catch RainError.signIn {
            try Task.checkCancellation()
            guard await draftNamespace() == key else { throw RainError.signIn }
            try await syncProfile()
            try Task.checkCancellation()
            guard await draftNamespace() == key else { throw RainError.signIn }
            guard !useWeb, let webRequest else { throw RainError.liveAccess }
            // Retry only this read, once, with the same website data store as the login page.
            do {
                let json = try await webRequest()
                let rows = try await checkedLessons(json, session: key)
                liveWebKey = key
                return rows
            } catch RainError.signIn {
                guard await draftNamespace() == key else { throw RainError.signIn }
                throw RainError.liveAccess
            }
        }
    }

    private func checkedLessons(_ json: RainJSON, session: String) async throws -> [RainJSON] {
        try Task.checkCancellation()
        guard await draftNamespace() == session else { throw RainError.signIn }
        if ["401", "403", "50000"].contains(json.text("code")) { throw RainError.signIn }
        guard ["", "0"].contains(json.text("code")),
              let rows = json.object("data")["onLessonClassrooms"] as? [RainJSON] else {
            throw RainError.response
        }
        return rows
    }

    func classroomSocket() async -> URLSessionWebSocketTask {
        var request = URLRequest(url: URL(string: "wss://changjiang.yuketang.cn/wsapp/")!)
        request.setValue(Self.origin.absoluteString, forHTTPHeaderField: "Origin")
        let jar = await cookieJar(path: "/wsapp/")
        request.setValue(HTTPCookie.requestHeaderFields(with: jar)["Cookie"], forHTTPHeaderField: "Cookie")
        return network.webSocketTask(with: request)
    }

    private func cookieJar(path: String) async -> [HTTPCookie] {
        await cookies.allCookies().filter { cookie in
            Self.isRainCookie(cookie) && (cookie.expiresDate.map { $0 > .now } ?? true)
                && (cookie.path == "/" || path == cookie.path || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/"))
        }
    }

    private static func isRainCookie(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return domain == origin.host || domain == "yuketang.cn"
    }

    func request(_ path: String, query: [URLQueryItem] = [], body: RainJSON? = nil,
                 referer: URL? = nil, lessonBearer: String? = nil) async throws -> RainJSON {
        var components = URLComponents(url: Self.origin, resolvingAgainstBaseURL: false)!
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw RainError.response }

        let jar = await cookieJar(path: path)
        let login = path == "/api/v3/user/login/app"
        let authentication = login || path == "/api/v3/user/code/send"
        guard authentication || jar.contains(where: { ["sessionid", "session_id"].contains($0.name.lowercased()) && !$0.value.isEmpty }) else {
            throw RainError.signIn
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("ykt", forHTTPHeaderField: "xtbz")
        request.setValue("app", forHTTPHeaderField: "x-client")
        request.setValue((referer ?? Self.origin.appendingPathComponent("")).absoluteString, forHTTPHeaderField: "Referer")
        request.setValue(jar.first(where: { $0.name == "csrftoken" })?.value, forHTTPHeaderField: "X-CSRFToken")
        if let lessonBearer { request.setValue("Bearer " + lessonBearer, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue(Self.origin.absoluteString, forHTTPHeaderField: "Origin")
        }
        request.setValue(HTTPCookie.requestHeaderFields(with: jar)["Cookie"], forHTTPHeaderField: "Cookie")
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RainError.response }
        // The login redirect can carry the session even when its destination has no JSON body.
        if let headers = http.allHeaderFields as? [String: String], http.value(forHTTPHeaderField: "Set-Cookie") != nil {
            // A scan or a profile refresh can rotate the session. Discard late replies after account changes.
            if !authentication {
                let current = await cookieJar(path: path)
                let names = ["sessionid", "session_id"]
                let sent = jar.first { names.contains($0.name.lowercased()) }?.value
                guard current.contains(where: { names.contains($0.name.lowercased()) && $0.value == sent }) else { throw RainError.signIn }
            }
            let issued = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url).filter(Self.isRainCookie)
            for cookie in issued { await cookies.setCookie(cookie) }
            if login, (300...399).contains(http.statusCode),
               issued.contains(where: { ["sessionid", "session_id"].contains($0.name.lowercased()) && !$0.value.isEmpty }) {
                return ["code": 0]
            }
        }
        if (300...399).contains(http.statusCode) || [401, 403].contains(http.statusCode) { throw RainError.signIn }
        guard (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? RainJSON else { throw RainError.response }
        if !authentication && RainCatalog.expired(json) { throw RainError.signIn }
        if path == "/v/course_meta/learning_list/", !(json["data"] is [RainJSON]) {
            let message = AssessmentFailure.note(json, fallback: "")
            if ["登录", "login", "session"].contains(where: { message.localizedCaseInsensitiveContains($0) }) { throw RainError.signIn }
        }
        if path == "/api/v3/lesson/checkin" {
            var result = json
            let bearer = ["set-auth-token", "authorization", "set-auth"].compactMap { http.value(forHTTPHeaderField: $0) }.first
            result["classAuthorization"] = bearer?.replacingOccurrences(of: "^Bearer ", with: "", options: [.regularExpression, .caseInsensitive])
            return result
        }
        return json
    }

    private func get(_ path: String, query: [URLQueryItem] = []) async throws -> RainJSON {
        let json = try await request(path, query: query)
        guard let payload = json["data"], !(payload is NSNull) else { throw RainError.response }
        return json
    }

    func courses() async throws -> [RainCourse] {
        guard let account = await draftNamespace() else { throw RainError.signIn }
        let paths = ["/v/course_meta/learning_list/", "/v2/api/web/courses/list", "/v2/api/web/classroom_archive"]
        var courses: [RainCourse] = []
        var seen = Set<String>()
        var valid = false
        var expired = false
        var failure: Error = RainError.response
        for path in paths {
            try Task.checkCancellation()
            guard await draftNamespace() == account else { throw RainError.signIn }
            do {
                let query: [URLQueryItem] = path.hasSuffix("/list") ? [.init(name:"identity",value:"2")] : []
                guard let rows = RainCatalog.rows(try await get(path, query:query)) else { continue }
                let parsed = rows.compactMap(RainCourse.init)
                if rows.isEmpty || !parsed.isEmpty { valid = true }
                courses += parsed.filter { seen.insert($0.id).inserted }
            } catch RainError.signIn { expired = true }
            catch { failure = error }
        }
        try Task.checkCancellation()
        guard await draftNamespace() == account else { throw RainError.signIn }
        if courses.isEmpty && expired { throw RainError.signIn }
        if !valid { throw failure }
        return courses
    }

    func upcoming() async throws -> [RainTask] {
        let json = try await get("/v/rain_exam/get_upcoming_exam/")
        guard let rows = RainCatalog.rows(json) else { throw RainError.response }
        return rows.compactMap(RainTask.init(upcoming:))
    }

    func leafInfo(_ task: RainTask) async throws -> RainJSON {
        guard Int64(task.classroomID) != nil, Int64(task.itemID) != nil else { throw RainError.response }
        let path = "/mooc-api/v1/lms/learn/leaf_info/\(task.classroomID)/\(task.itemID)/"
        return try await get(path, query: [.init(name: "classroom_id", value: task.classroomID)]).object("data")
    }

    func examIdentifier(_ task: RainTask) async throws -> String {
        if task.directExam { return task.itemID }
        let info = try await leafInfo(task).object("content_info")
        return [info.text("leaf_type_id"), info.text("courseware_id")].first { Int64($0) != nil && $0 != "0" } ?? task.itemID
    }

    func examCover(_ task: RainTask, id: String) async throws -> RainJSON {
        let referral = Self.origin.appendingPathComponent("v2/web/exam/\(task.classroomID)/\(id)")
        return try await request("/v/exam/cover", query: [
            .init(name: "exam_id", value: id), .init(name: "classroom_id", value: task.classroomID)
        ], referer: referral).object("data")
    }

    func chapters(_ course: RainCourse) async throws -> [RainChapter] {
        let json = try await get("/mooc-api/v1/lms/learn/course/chapter", query: [
            .init(name: "cid", value: course.id), .init(name: "sku_id", value: course.sku)
        ])
        guard let rows = json.object("data")["course_chapter"] as? [RainJSON] else { throw RainError.response }
        return RainCatalog.chapters(rows,course:course)
    }

    func lessons(_ course: RainCourse, page: Int) async throws -> (items: [RainLesson], more: Bool) {
        let limit = 40
        let json = try await get("/v2/api/web/logs/learn/\(course.id)", query: [
            .init(name: "actype", value: "-1"), .init(name: "page", value: String(page)),
            .init(name: "offset", value: String(limit)), .init(name: "sort", value: "-1")
        ])
        guard let rows = json.object("data")["activities"] as? [RainJSON] else { throw RainError.response }
        return (rows.compactMap(RainLesson.init), rows.count >= limit)
    }

    func slides(_ lesson: RainLesson) async throws -> (urls: [URL], replay: Bool) {
        var fallback: [URL] = []
        let now = URLQueryItem(name: "front_time", value: String(Int64(Date().timeIntervalSince1970 * 1000)))
        for id in lesson.lessonIDs {
            try Task.checkCancellation()
            let identifier = URLQueryItem(name: "lesson_id", value: id)
            guard let review = try? await get("/api/v3/classroom-report/student/review", query: [identifier, now]) else {
                continue
            }
            let data = review.object("data")
            if let presentation = RainSlides.presentation(in: data, excluded: Set(lesson.lessonIDs)),
               let response = try? await get("/api/v3/classroom-report/student/ppt", query: [
                   identifier, now, .init(name: "presentationId", value: presentation)
               ]) {
                let images = RainSlides.images(in: response.object("data"))
                if !images.isEmpty { return (images, false) }
            }
            if fallback.isEmpty { fallback = RainSlides.timeline(in: data) }
        }
        if !fallback.isEmpty { return (fallback, true) }
        for id in lesson.lessonIDs {
            try Task.checkCancellation()
            if let replay = try? await get("/api/v3/lesson-summary/replay", query: [.init(name: "lesson_id", value: id)]) {
                let images = RainSlides.timeline(in: replay.object("data"))
                if !images.isEmpty { return (images, true) }
            }
            if let details = try? await get("/v2/api/web/lessonafter/\(id)") {
                let images = RainSlides.images(in: details.object("data"))
                if !images.isEmpty { return (images, false) }
            }
        }
        throw RainError.slidesUnavailable
    }

    func image(at url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(Self.origin.absoluteString + "/", forHTTPHeaderField: "Referer")
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let mime = http.mimeType, mime.hasPrefix("image/") else { throw RainError.response }
        return data
    }
}

enum RainSlides {
    private static let imageKeys = ["cover", "coverAlt", "cover_alt", "thumbnail", "img", "image",
                                    "imageUrl", "image_url", "coverUrl", "cover_url", "url", "src", "path"]
    private static let pageKeys = ["index", "si", "page", "pageno", "page_no", "order", "seq"]

    private static func url(_ raw: String) -> URL? {
        guard raw.contains("/") else { return nil }
        let secure = raw.hasPrefix("http://") ? "https://" + raw.dropFirst(7) : raw
        guard let value = URL(string: secure, relativeTo: RainAPI.origin)?.absoluteURL,
              value.scheme == "https", value.host != nil, value.user == nil, value.password == nil else { return nil }
        return value
    }

    private static func objects(_ value: Any, depth: Int = 0) -> [RainJSON] {
        guard depth < 10 else { return [] }
        if let row = value as? RainJSON { return [row] + row.values.flatMap { objects($0, depth: depth + 1) } }
        if let array = value as? [Any] { return array.flatMap { objects($0, depth: depth + 1) } }
        return []
    }

    static func presentation(in data: Any, excluded: Set<String>) -> String? {
        for row in objects(data) {
            let values = ["presentationId", "presentation_id", "presId", "pres_id", "presentation"].map { row.text($0) }
            let detail = row.object("presentation")
            let ids = values + ["id", "presentationId", "presentation_id"].map { detail.text($0) }
            if let id = ids.first(where: { $0.count >= 10 && $0.allSatisfy(\.isNumber) && !excluded.contains($0) }) {
                return id
            }
        }
        return nil
    }

    static func timeline(in data: Any) -> [URL] {
        var pages: [Int: URL] = [:]
        for row in objects(data) {
            let type = row.text("type")
            guard type.isEmpty || type == "slide",
                  let page = Int(row.text("si")) ?? Int(row.text("index")),
                  let image = url(row.text("cover")) ?? url(row.text("Cover")) else { continue }
            if pages[page] == nil { pages[page] = image }
        }
        return pages.keys.sorted().compactMap { pages[$0] }
    }

    static func images(in data: Any) -> [URL] {
        let preferred = Set(["slides", "slide", "slidelist", "coverlist", "pages", "presentationlist"])
        var best: [URL] = []
        var bestScore = 0
        func collect(_ value: Any, named: Bool, depth: Int) {
            guard depth < 9 else { return }
            if let row = value as? RainJSON {
                for key in row.keys.sorted() {
                    if let child = row[key] {
                        collect(child, named: preferred.contains(key.lowercased()), depth: depth + 1)
                    }
                }
            } else if let rows = value as? [Any] {
                let entries: [(Int?, URL)] = rows.compactMap { value in
                    if named, let raw = value as? String, let image = url(raw) { return (nil, image) }
                    guard let row = value as? RainJSON,
                          let image = imageKeys.lazy.compactMap({ url(row.text($0)) }).first else { return nil }
                    return (pageKeys.lazy.compactMap { Int(row.text($0)) }.first, image)
                }
                if named || entries.count >= 2 {
                    let score = entries.count + (named ? 1000 : 0)
                    if !entries.isEmpty, score > bestScore {
                        bestScore = score
                        if entries.allSatisfy({ $0.0 != nil }) {
                            best = entries.sorted { ($0.0 ?? 0) < ($1.0 ?? 0) }.map { $0.1 }
                        } else {
                            best = entries.map { $0.1 }
                        }
                    }
                }
                for row in rows { collect(row, named: false, depth: depth + 1) }
            }
        }
        collect(data, named: false, depth: 0)
        var seen = Set<URL>()
        return best.filter { seen.insert($0).inserted }
    }
}

extension Error {
    var toolboxMessage: String {
        guard let error = self as? URLError else { return localizedDescription }
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost: return "网络连接已断开，请检查 Wi-Fi 或流量后重试。"
        case .timedOut: return "请求超时，请稍后重试。"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return "无法连接服务器，请稍后重试。"
        case .secureConnectionFailed, .serverCertificateUntrusted: return "安全连接失败，请检查设备时间或换个网络。"
        default: return error.localizedDescription
        }
    }
}
