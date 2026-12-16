import Foundation

enum AssessmentFailure: LocalizedError {
    case message(String)
    case alreadySubmitted

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .alreadySubmitted: "雨课堂显示这份答卷已经提交。"
        }
    }

    static func note(_ response: RainJSON, fallback: String) -> String {
        ["errmsg", "msg", "message"].map { response.text($0) }.first { !$0.isEmpty } ?? fallback
    }

    static func verify(_ response: RainJSON, lms: Bool = false, fallback: String) throws {
        let note = note(response, fallback: fallback)
        if (!lms && note.contains("已提交") && !note.contains("提交成功")) || ["已交卷", "已经交", "交过卷", "重复提交", "不可重复", "already submitted"].contains(where: { note.localizedCaseInsensitiveContains($0) }) {
            throw Self.alreadySubmitted
        }
        let code = response.text(lms ? "code" : "errcode")
        let success = code == "0" || (code.isEmpty && response["success"] as? Bool == true)
            || (lms && code.isEmpty && !response.object("data").isEmpty && response["success"] == nil)
        guard success else { throw Self.message(note) }
        let serverNote = Self.note(response, fallback: "")
        if ["失败", "拒绝", "不能", "不允许"].contains(where: serverNote.contains) { throw Self.message(serverNote) }
    }
}

struct RainAnswer: Codable, Equatable {
    var choices: [String] = []
    var blanks: [String: String] = [:]
    var text = ""
    var pictures: [String] = []

    init() {}

    init(_ value: Any?, blanks fallback: RainJSON = [:]) {
        blanks = fallback.reduce(into: [:]) { result, field in
            if let value = field.value as? String, !value.isEmpty { result[field.key] = value }
        }
        if let selected = value as? [String] {
            choices = selected.map { $0.uppercased() }
        } else if let selected = value as? String {
            choices = selected.uppercased().filter { ("A"..."Z").contains($0) }.map(String.init)
        } else if let fields = value as? RainJSON {
            text = fields.text("content")
            for key in fields.keys where Int(key) != nil {
                let value = fields.text(key)
                if !value.isEmpty { blanks[key] = value }
            }
            pictures = (fields["pics"] as? [Any] ?? []).compactMap { item in
                let raw = (item as? String) ?? (item as? RainJSON)?.text("pic") ?? ""
                return RainQuestion.imageURL(raw, base: RainAPI.origin)?.absoluteString
            }
        }
    }

    var empty: Bool {
        choices.isEmpty && blanks.values.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pictures.isEmpty
    }

    func result(for question: RainQuestion, quiz: Bool) -> Any? {
        if !question.options.isEmpty {
            let keys = question.options.map(\.id).filter { choices.contains($0) }
            return keys.isEmpty ? nil : quiz ? keys.joined() as Any : keys
        }
        if question.blankCount > 0 {
            let fields = blanks.filter { key, value in
                guard let number = Int(key), (1...question.blankCount).contains(number) else { return false }
                return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return fields.isEmpty ? nil : fields
        }
        guard question.subjective, !empty else { return nil }
        if quiz { return text.isEmpty ? nil : ["1": text] }
        return ["content": text, "pics": pictures.map { ["pic": $0, "thumb": $0] },
                "audios": [], "attachments": ["filelist": []]]
    }
}

struct RainQuestion: Identifiable {
    struct Option: Identifiable {
        let id: String
        let html: String
        var bounds: CGRect? = nil
    }
    struct Shape {
        let left: Double
        let top: Double
        let width: Double
        let height: Double
        let text: String
        let image: URL?
    }

    let id: String
    let type: String
    let html: String
    let options: [Option]
    let blankCount: Int
    let base: URL
    let shapes: [Shape]
    let canvasWidth: Double
    let canvasHeight: Double
    let saved: RainAnswer
    let score: Double
    var section = ""
    var typeName: String {
        if subjective { return "主观题" }
        if blankCount > 0 { return "填空题" }
        if type == "6" || type.contains("Judge") || type.contains("True") { return "判断题" }
        if type == "3" || type.contains("Polling") { return "投票" }
        if !options.isEmpty { return multiple ? "多选题" : "单选题" }
        return "题目"
    }
    var multiple: Bool { ["2", "3"].contains(type) || type.contains("Multiple") || type.contains("Polling") }
    var subjective: Bool { type == "5" || type.contains("Short") || type.contains("Subject") }

    init?(row: RainJSON, base: URL) {
        let content = row.object("content").isEmpty ? row : row.object("content")
        let identifiers = [row.text("problem_id"), row.text("id"), content.text("_id"), content.text("ProblemID")]
        guard let id = identifiers.first(where: { !$0.isEmpty && $0 != "0" }) else { return nil }
        self.id = id
        self.base = base
        type = content.text("ProblemType")
        score = Double(content.text("Score")) ?? Double(content.text("score")) ?? 1
        let parts = content["_Body"] as? [String] ?? []
        let markers = parts.filter { $0.trimmingCharacters(in: .whitespaces).range(of: #"^(_{2,}|\$\d+\$)$"#, options: .regularExpression) != nil }
        html = ["Body", "body", "Content", "content", "Stem"].map { content.text($0) }
            .first { !$0.isEmpty } ?? parts.map { markers.contains($0) ? " ____ " : $0 }.joined()
        let parsedOptions = content.rows("Options").compactMap { option -> Option? in
            let key = option.text("key").isEmpty ? option.text("Key") : option.text("key")
            return key.isEmpty ? nil : .init(id: key, html: option.text("value").isEmpty ? option.text("Value") : option.text("value"))
        }
        options = parsedOptions.isEmpty && (type == "6" || type.contains("Judge") || type.contains("True"))
            ? [.init(id: "A", html: "正确"), .init(id: "B", html: "错误")] : parsedOptions
        let blanks = Int(content.text("Blanks")) ?? (content["Blanks"] as? [Any])?.count ?? 0
        let fill = type == "4" || type.contains("Fill") || type.contains("Blank")
        blankCount = min(100, max(fill ? 1 : 0, blanks, fill || options.isEmpty && type.isEmpty ? markers.count : 0))
        let user = row.object("user")
        saved = RainAnswer(user["answer"], blanks: user.object("my_answers"))
        shapes = []
        canvasWidth = 450
        canvasHeight = 720
    }

    init?(slide: RainJSON, width: Double, height: Double, cache: RainJSON) {
        let problem = slide.object("Problem")
        id = problem.text("ProblemID")
        guard !id.isEmpty, id != "0" else { return nil }
        type = problem.text("Type")
        html = ""
        base = RainAPI.origin
        score = Double(problem.text("Score")) ?? 1
        let blanks = problem.rows("Blanks")
        let fill = type == "4" || type.contains("Fill") || type.contains("Blank")
        blankCount = min(100, max(fill ? 1 : 0, blanks.compactMap { Int($0.text("Num")) }.max() ?? blanks.count))
        canvasWidth = width.isFinite && width > 0 ? width : 450
        canvasHeight = height.isFinite && height > 0 ? height : 720
        shapes = slide.rows("Shapes").sorted {
            (Double($0.text("ZOrderPosition")) ?? 0) < (Double($1.text("ZOrderPosition")) ?? 0)
        }.compactMap { shape in
            let text = shape.rows("Paragraphs").flatMap { $0.rows("Lines") }
                .map { $0.text("Html").isEmpty ? $0.text("Text") : $0.text("Html") }.joined(separator: "<br>")
            let image = Self.imageURL(shape.text("URL"), base: RainAPI.origin)
            guard !text.isEmpty || image != nil,
                  let w = Double(shape.text("Width")), w.isFinite, w > 0,
                  let h = Double(shape.text("Height")), h.isFinite, h > 0 else { return nil }
            let x = Double(shape.text("Left")) ?? 0
            let y = Double(shape.text("Top")) ?? 0
            guard x.isFinite, y.isFinite else { return nil }
            return Shape(left: x, top: y, width: w, height: h, text: text, image: image)
        }
        let rendered = shapes
        let pageWidth = canvasWidth
        let pageHeight = canvasHeight
        let bullets = problem.rows("Bullets")
        var seen = Set<String>()
        options = bullets.compactMap { bullet in
            let label = bullet.text("Label")
            guard !label.isEmpty, seen.insert(label).inserted else { return nil }
            var option = Option(id: label, html: "")
            guard let x = Double(bullet.text("Left")), let y = Double(bullet.text("Top")), x.isFinite, y.isFinite else { return option }
            let height = Double(bullet.text("Height")) ?? 43
            let center = y + height / 2
            // A tall stem image may overlap every bullet. Choose the closest row by vertical center.
            let candidates = rendered.filter { $0.left >= x && center >= $0.top && center <= $0.top + $0.height }
            let row = candidates.min { abs($0.top + $0.height / 2 - center) < abs($1.top + $1.height / 2 - center) }
            let next = bullets.filter { abs((Double($0.text("Top")) ?? -100) - y) < 1 }
                .compactMap { Double($0.text("Left")) }.filter { $0 > x }.min() ?? pageWidth
            let bounds = CGRect(x: x, y: row?.top ?? y, width: next - x, height: row?.height ?? max(30, height))
                .intersection(CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))
            if !bounds.isEmpty { option.bounds = bounds }
            return option
        }
        var answer = RainAnswer(cache[id])
        if type.contains("Subject") || type.contains("Short") || type == "5" {
            if answer.text.isEmpty { answer.text = answer.blanks["1"] ?? "" }
        } else if blankCount > 0 && answer.blanks.isEmpty && !answer.text.isEmpty {
            answer.blanks = ["1": answer.text]
        }
        saved = answer
    }

    static func imageURL(_ raw: String, base: URL) -> URL? {
        guard !raw.isEmpty else { return nil }
        let normalized = raw.hasPrefix("http://") ? "https://" + raw.dropFirst(7) : raw
        guard let url = URL(string: normalized, relativeTo: base)?.absoluteURL,
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

struct RainPaper {
    let businessID: String
    let questions: [RainQuestion]
    let deadline: Date?
    var started = false
    var saved: [String: RainAnswer] = [:]
}

@MainActor
final class RainAssessment {
    private let api: RainAPI
    let task: RainTask
    private var exam: RainExamConnection?

    init(api: RainAPI, task: RainTask) {
        self.api = api
        self.task = task
    }

    func load() async throws -> RainPaper {
        let cid = task.classroomID
        let leaf = task.itemID
        guard let _ = Int64(cid), let _ = Int64(leaf) else { throw RainError.response }
        let query = [URLQueryItem(name: "classroom_id", value: cid)]
        if task.kind == .exam {
            let id = try await api.examIdentifier(task)
            let connection = try await RainExamConnection.prepare(api: api, task: task, identifier: id)
            exam = connection
            return RainPaper(businessID: id, questions: [], deadline: connection.deadline)
        }
        let detail = try await api.leafInfo(task)
        let info = detail.object("content_info")
        let businessID = [info.text("leaf_type_id"), info.text("courseware_id")]
            .first(where: { !$0.isEmpty && $0 != "0" }) ?? ""
        guard Int64(businessID) != nil else { throw RainError.response }
        switch task.kind {
        case .assignment:
            let sku = Int64(detail.text("sku_id")) == nil ? cid : detail.text("sku_id")
            let payload = try await api.request("/mooc-api/v1/lms/exercise/get_exercise_list/\(businessID)/\(sku)/")
            return try paper(businessID, questions: payload.object("data").rows("problems")
                .compactMap { RainQuestion(row: $0, base: RainAPI.origin) }, deadline: task.deadline)
        case .quiz:
            let arguments = query + [.init(name: "quiz_id", value: businessID)]
            let details = try await api.request("/v2/api/web/quiz/quiz_info", query: arguments)
            try AssessmentFailure.verify(details, fallback: "试卷信息加载失败。")
            let content = try await api.request("/v2/api/web/quiz/shapes", query: arguments).object("data").object("content")
            let raw = (try? await api.request("/v2/api/web/quiz/get_result_cache", query: arguments))?.object("data") ?? [:]
            let cache = raw.object("data").isEmpty ? raw : raw.object("data")
            let items = content.rows("Slides").compactMap {
                RainQuestion(slide: $0, width: Double(content.text("Width")) ?? 450,
                             height: Double(content.text("Height")) ?? 720, cache: cache)
            }
            return try paper(businessID, questions: items, deadline: details.object("data").timestamp("deadline") ?? task.deadline)
        case .exam, .lesson:
            throw RainError.response
        }
    }

    func start(_ initial: RainPaper) async throws -> RainPaper {
        if let deadline = initial.deadline, deadline <= .now { throw AssessmentFailure.message("已经截止，无法开始。") }
        switch task.kind {
        case .quiz:
            let response = try await api.request("/v2/api/web/quiz/start_quiz", body: [
                "classroom_id": task.classroomID, "quiz_id": initial.businessID
            ])
            try AssessmentFailure.verify(response, fallback: "试卷开始失败。")
            var paper = initial
            paper.started = true
            let info = response.object("data")
            if let deadline = info.timestamp("deadline") {
                return RainPaper(businessID: paper.businessID, questions: paper.questions, deadline: deadline, started: true)
            }
            return paper
        case .exam:
            guard let exam else { throw RainError.response }
            return try await exam.start()
        default:
            return initial
        }
    }

    func submit(question: RainQuestion, answer: RainAnswer) async throws -> String {
        guard !task.completed, (task.deadline ?? .distantFuture) > .now else { throw AssessmentFailure.message("作业已完成或已截止。") }
        if question.blankCount > 0 && (1...question.blankCount).contains(where: { (answer.blanks[String($0)] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw AssessmentFailure.message("请填完所有空再提交。")
        }
        guard let result = answer.result(for: question, quiz: false), let cid = Int64(task.classroomID) else { throw RainError.response }
        let key = question.blankCount > 0 ? "answers" : "answer"
        let response = try await api.request("/mooc-api/v1/lms/exercise/problem_apply/", body: [
            "classroom_id": cid, "problem_id": question.id, key: result
        ])
        try AssessmentFailure.verify(response, lms: true, fallback: "本题提交失败。")
        let data = response.object("data")
        let correct = data["is_right"] as? Bool
        var status = correct == true ? "回答正确。" : correct == false && question.type == "1" ? "回答有误。" : "本题已提交。"
        if let score = Double(data.text("my_score")), score.isFinite { status += "得分 \(data.text("my_score"))。" }
        if let count = Int(data.text("left_times")), count >= 0 { status += "剩余 \(count) 次重做机会。" }
        return status
    }

    func save(paper: RainPaper, answers: [String: RainAnswer]) async throws {
        if task.kind == .exam {
            guard let exam else { throw RainError.response }
            try await exam.save(paper: paper, answers: answers)
        } else if task.kind == .quiz {
            let seconds = Int64(Date().timeIntervalSince1970)
            let results: [RainJSON] = paper.questions.compactMap { question in
                guard let value = answers[question.id]?.result(for: question, quiz: true) else { return nil }
                return ["problemID": question.id, "result": value, "time": seconds]
            }
            guard !results.isEmpty else { return }
            let response = try await api.request("/v2/api/web/quiz/cache_each_result", body: [
                "classroom_id": task.classroomID, "quiz_id": paper.businessID, "results": results
            ])
            try AssessmentFailure.verify(response, fallback: "试卷草稿暂存失败。")
        }
    }

    func submit(paper: RainPaper, answers: [String: RainAnswer]) async throws {
        guard paper.started, (paper.deadline ?? .distantFuture) > .now else { throw AssessmentFailure.message("答卷未开始或已经截止。") }
        if task.kind == .exam {
            guard let exam else { throw RainError.response }
            try await exam.save(paper: paper, answers: answers)
            do { try await exam.submit() }
            catch AssessmentFailure.alreadySubmitted { throw AssessmentFailure.alreadySubmitted }
            catch { throw AssessmentFailure.message("答案已保存。交卷状态未确认，请在官方页面确认。") }
            return
        }
        let seconds = Int64(Date().timeIntervalSince1970)
        let results: [RainJSON] = paper.questions.compactMap { question in
            guard let value = answers[question.id]?.result(for: question, quiz: true) else { return nil }
            return ["problem_id": question.id, "result": value, "submit_time": seconds]
        }
        guard !results.isEmpty else { throw AssessmentFailure.message("请先作答。") }
        let body: RainJSON = ["quiz_id": paper.businessID, "classroom_id": task.classroomID, "data": results]
        do {
            let response = try await api.request("/v2/api/web/quiz/entire_quiz_submit", body: body)
            do {
                try AssessmentFailure.verify(response, fallback: "交卷状态未确认。")
            } catch AssessmentFailure.alreadySubmitted {
                throw AssessmentFailure.alreadySubmitted
            } catch {
                // An ambiguous reply is not permission to submit a second time.
                guard let code = Int(response.text("errcode")), code != 0, response["success"] as? Bool != true else { throw error }
                let retry = try await api.request("/v2/api/web/quiz/retry_quiz_submit", body: body)
                try AssessmentFailure.verify(retry, fallback: "交卷失败。")
            }
        } catch AssessmentFailure.alreadySubmitted {
            throw AssessmentFailure.alreadySubmitted
        } catch {
            let saved = (try? await save(paper: paper, answers: answers)) != nil
            let message = saved ? "答案已暂存到雨课堂。" : "请保留本机草稿。"
            throw AssessmentFailure.message("交卷状态未确认。" + message + "请在官方页面核对。")
        }
    }

    func upload(_ data: Data) async throws -> String {
        guard !data.isEmpty, data.count <= 10 * 1024 * 1024 else {
            throw AssessmentFailure.message("请选择 10 MB 以内的图片。")
        }
        let credentials = try await api.request("/v2/api/web/generate_qiniu_token", body: [
            "bucket_name": "cms-attachment", "expired_time": 3600
        ])
        let token = credentials.object("data").text("token")
        guard !token.isEmpty else { throw RainError.response }
        let key = "subject_file/\(Int64(Date().timeIntervalSince1970 * 1000))/\(task.classroomID)_\(UUID().uuidString).jpg"
        let boundary = UUID().uuidString
        var payload = Data()
        for (field, value) in [("token", token), ("key", key)] {
            payload.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"\r\n\r\n\(value)\r\n".utf8))
        }
        payload.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"upload.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        payload.append(data)
        payload.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: URL(string: "https://upload.qiniup.com")!, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let uploader = URLSession(configuration: .ephemeral, delegate: SameOriginRedirect(), delegateQueue: nil)
        defer { uploader.finishTasksAndInvalidate() }
        let (received, response) = try await uploader.upload(for: request, from: payload)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let object = try JSONSerialization.jsonObject(with: received) as? RainJSON,
              object.text("key") == key else { throw RainError.response }
        return URL(string: "https://qn-scd1.yuketang.cn")!.appendingPathComponent(key).absoluteString
    }

    private func paper(_ id: String, questions: [RainQuestion], deadline: Date?) throws -> RainPaper {
        var seen = Set<String>()
        let items = questions.filter { seen.insert($0.id).inserted }
        guard !items.isEmpty else { throw AssessmentFailure.message("暂时无法读取题目。") }
        return RainPaper(businessID: id, questions: items, deadline: deadline)
    }
}

final class SameOriginRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let source = task.originalRequest?.url
        let destination = request.url
        let sameOrigin = source?.scheme == "https" && destination?.scheme == "https"
            && source?.host == destination?.host && source?.port == destination?.port
            && destination?.user == nil && destination?.password == nil
        completionHandler(sameOrigin ? request : nil)
    }
}

@MainActor
private final class RainExamConnection {
    let deadline: Date?
    private let api: RainAPI
    private let examID: String
    private let classroomID: String
    private let referer: URL
    private var origin: URL?
    private let session = URLSession(configuration: .ephemeral, delegate: SameOriginRedirect(), delegateQueue: nil)

    deinit { session.invalidateAndCancel() }

    private init(api: RainAPI, examID: String, classroomID: String, referer: URL, deadline: Date?) {
        self.api = api
        self.examID = examID
        self.classroomID = classroomID
        self.referer = referer
        self.deadline = deadline
    }

    static func prepare(api: RainAPI, task: RainTask, identifier: String) async throws -> RainExamConnection {
        let referral = RainAPI.origin.appendingPathComponent("v2/web/exam/\(task.classroomID)/\(identifier)")
        let cover = try await api.examCover(task, id: identifier)
        guard !cover.isEmpty else { throw RainError.response }
        if (Int(cover.object("result").text("status")) ?? 0) >= 3 { throw AssessmentFailure.alreadySubmitted }
        let monitoring = cover.object("face_auth_status")
        let keys = ["online_proctor", "web_random_take_face_photo", "screen_capture", "face_auth_required", "require_face_auth"]
        if keys.contains(where: { ["1", "true"].contains(monitoring.text($0).lowercased())
            || ["1", "true"].contains(cover.text($0).lowercased()) }) {
            throw AssessmentFailure.message("这场考试需要身份核验或监考，请在雨课堂官方界面完成。")
        }
        if let start = cover.timestamp("start_time"), start > .now {
            throw AssessmentFailure.message("开考时间为 \(start.formatted(date: .abbreviated, time: .shortened))。")
        }
        let deadline = cover.timestamp("deadline") ?? task.deadline
        if let deadline, deadline <= .now { throw AssessmentFailure.message("这场考试已经截止。") }
        return RainExamConnection(api: api, examID: identifier, classroomID: task.classroomID,
                                  referer: referral, deadline: deadline)
    }

    func start() async throws -> RainPaper {
        if origin == nil { try await login() }
        var payload = try await request("/exam_room/show_paper", query: [.init(name: "exam_id", value: examID)])
        let status = AssessmentFailure.note(payload, fallback: "")
        let closed = status.contains("尚未开始") || status.contains("未开始")
            || status.lowercased().contains("not start") || status.lowercased().contains("not_start")
        let emptyPaper = (try? AssessmentFailure.verify(payload, fallback: "读取失败。")) != nil
            && payload.object("data").rows("problems").isEmpty
        if closed || emptyPaper {
            let result = try await request("/exam_room/start_paper", body: ["exam_id": examID])
            try AssessmentFailure.verify(result, fallback: "开启考试失败。")
            payload = try await request("/exam_room/show_paper", query: [.init(name: "exam_id", value: examID)])
        }
        try AssessmentFailure.verify(payload, fallback: "暂时无法获取考试卷面。")
        let data = payload.object("data")
        let raw = data.rows("problems")
        let groups = data["has_problem_dict"] as? Bool == true ? raw : [["problems": raw]]
        guard let origin else { throw RainError.response }
        var seen = Set<String>()
        var questions: [RainQuestion] = []
        for group in groups {
            var section = group.text("title")
            for row in group.rows("problems") {
                guard var question = RainQuestion(row: row, base: origin), seen.insert(question.id).inserted else { continue }
                question.section = section
                section = ""
                questions.append(question)
            }
        }
        guard !questions.isEmpty else { throw AssessmentFailure.message("暂时无法读取考试题目。") }
        let cached = (try? await request("/exam_room/cache_results", query: [.init(name: "exam_id", value: examID)]))?.object("data") ?? [:]
        let records = cached.rows("results").isEmpty ? cached.rows("result") : cached.rows("results")
        var answers: [String: RainAnswer] = [:]
        for record in records {
            let id = record.text("problem_id").isEmpty ? record.text("ProblemID") : record.text("problem_id")
            if seen.contains(id) { answers[id] = RainAnswer(record["result"]) }
        }
        return RainPaper(businessID: examID, questions: questions, deadline: data.timestamp("deadline") ?? deadline,
                         started: true, saved: answers)
    }

    func save(paper: RainPaper, answers: [String: RainAnswer]) async throws {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let results: [RainJSON] = paper.questions.compactMap { question in
            guard let result = answers[question.id]?.result(for: question, quiz: false) else { return nil }
            let identifier: Any = Int64(question.id).map { $0 as Any } ?? question.id
            return ["problem_id": identifier, "result": result, "time": now]
        }
        guard !results.isEmpty else { return }
        let response = try await request("/exam_room/answer_problem", body: [
            "exam_id": examID, "record": [], "results": results
        ])
        try AssessmentFailure.verify(response, fallback: "考试答案保存失败。")
    }

    func submit() async throws {
        let response = try await request("/exam_room/submit_paper", body: ["exam_id": examID])
        try AssessmentFailure.verify(response, fallback: "考试系统未确认交卷。")
    }

    private func login() async throws {
        let reply = try await api.request("/v/exam/gen_token", body: [
            "exam_id": examID, "classroom_id": classroomID
        ], referer: referer).object("data")
        let token = reply.text("token")
        let user = reply.text("user_id")
        let raw = reply.text("exam_host").isEmpty ? "https://examination.xuetangx.com" : reply.text("exam_host")
        guard !token.isEmpty, !user.isEmpty,
              let candidate = URL(string: raw), candidate.scheme == "https", candidate.user == nil,
              candidate.password == nil, candidate.port == nil || candidate.port == 443,
              let host = candidate.host, ["yuketang.cn", "xuetangx.com"].contains(where: {
                  host == $0 || host.hasSuffix("." + $0)
              }) else {
            throw AssessmentFailure.message("这场考试的登录入口请通过雨课堂官方页面打开。")
        }
        var base = URLComponents()
        base.scheme = "https"
        base.host = host
        guard let origin = base.url else { throw RainError.response }
        var next = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        next.path = "/exam/\(examID)"
        next.queryItems = [.init(name: "isFrom", value: "2")]
        var entry = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        entry.path = "/login"
        entry.queryItems = [
            .init(name: "exam_id", value: examID), .init(name: "user_id", value: user),
            .init(name: "crypt", value: token), .init(name: "next", value: next.url?.absoluteString),
            .init(name: "language", value: "zh")
        ]
        guard let loginURL = entry.url else { throw RainError.response }
        let (_, response) = try await session.data(from: loginURL)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status),
              response.url?.host == origin.host else { throw RainError.signIn }
        self.origin = origin
    }

    private func request(_ path: String, query: [URLQueryItem] = [], body: RainJSON? = nil) async throws -> RainJSON {
        guard let origin else { throw RainError.signIn }
        var components = URLComponents(url: origin, resolvingAgainstBaseURL: false)!
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw RainError.response }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("cloud", forHTTPHeaderField: "xtbz")
        request.setValue("web", forHTTPHeaderField: "x-client")
        request.setValue(origin.appendingPathComponent("exam/\(examID)").absoluteString + "?isFrom=2", forHTTPHeaderField: "Referer")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        }
        let (bytes, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status),
              response.url?.host == origin.host, let json = try? JSONSerialization.jsonObject(with: bytes) as? RainJSON
        else { throw RainError.response }
        return json
    }
}
