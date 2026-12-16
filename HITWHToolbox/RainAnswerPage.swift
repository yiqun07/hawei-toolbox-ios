import CryptoKit
import PhotosUI
import SwiftUI
import WebKit

struct RainAnswerPage: View {
    let api: RainAPI
    let task: RainTask

    @State private var assessment: RainAssessment?
    @State private var paper: RainPaper?
    @State private var answers: [String: RainAnswer] = [:]
    @State private var submittedQuestions: [String: RainAnswer] = [:]
    @State private var submitted = false
    @State private var selected = 0
    @State private var busy = false
    @State private var syncing = false
    @State private var notice: String?
    @State private var confirm: Confirmation?
    @State private var photo: PhotosPickerItem?
    @State private var showOfficial = false
    @State private var draftURL: URL?
    @State private var saveTask: Task<Void, Never>?

    private enum Confirmation: String, Identifiable {
        case start = "开始作答"
        case submit = "确认交卷"
        var id: Self { self }
    }

    var body: some View {
        Group {
            if let paper, !paper.questions.isEmpty {
                questionList(paper)
            } else if busy {
                ProgressView("正在加载题目")
            } else {
                List {
                    Section {
                        Text(task.title).font(.headline)
                        if let notice { Text(notice).foregroundStyle(.secondary) }
                        if paper != nil, !submitted {
                            Button(task.kind == .exam ? "开始考试" : "开始试卷") { confirm = .start }
                        } else if !submitted {
                            Button("重试") { Task { await load() } }
                        }
                        Button("打开雨课堂") { showOfficial = true }
                    }
                }
            }
        }
        .navigationTitle(task.kind.rawValue + "作答")
        .navigationBarTitleDisplayMode(.inline)
        .task { if assessment == nil { await load() } }
        .sheet(isPresented: $showOfficial) { RainWebsiteSheet() }
        .confirmationDialog(confirm?.rawValue ?? "", isPresented: Binding(
            get: { confirm != nil },
            set: { if !$0 { confirm = nil } }
        ), titleVisibility: .visible, presenting: confirm) { action in
            Button(action.rawValue, role: action == .submit ? .destructive : nil) {
                if action == .start { Task { await start() } }
                else { Task { await submitPaper() } }
            }
        } message: { action in
            if action == .start {
                Text("开始后，雨课堂可能开始计时。")
            } else {
                if let paper {
                    Text("已答 \(answered(paper)) 题，还有 \(paper.questions.count - answered(paper)) 题未答。确认交卷后无法撤回。")
                }
            }
        }
        .onDisappear { saveTask?.cancel() }
    }

    @State private var answerSheet = false
    @State private var showCamera = false
    @State private var showPhotos = false
    @State private var uploadQuestion = ""
    @State private var receipts: [String: String] = [:]
    @State private var jump: Int?
    @State private var now = Date()
    private var expired: Bool { (paper?.deadline ?? task.deadline ?? .distantFuture) <= now }

    private func answered(_ paper: RainPaper) -> Int {
        paper.questions.filter { question in
            if task.kind == .assignment { return submittedQuestions[question.id] == answer(question.id) }
            return !answer(question.id).empty
        }.count
    }

    private func questionList(_ paper: RainPaper) -> some View {
        let quiz = task.kind == .quiz
        let editable = !busy && !submitted && !expired && !task.completed && (task.kind == .assignment || paper.started)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    header(paper).id("top")
                    if quiz {
                        let index = min(selected, paper.questions.count - 1)
                        card(paper.questions[index], index: index, editable: editable)
                    } else {
                        ForEach(Array(paper.questions.enumerated()), id: \.element.id) { index, item in
                            if !item.section.isEmpty { Text(item.section).font(.title3.bold()) }
                            card(item, index: index, editable: editable).id(index)
                        }
                    }
                    Button("在官方页面查看") { showOfficial = true }.font(.footnote)
                }
                .padding(16)
                .frame(maxWidth: 760)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { actions(paper, editable: editable) }
            .onChange(of: selected) {
                proxy.scrollTo("top", anchor: .top)
            }
            .sheet(isPresented: $answerSheet, onDismiss: {
                if let jump {
                    if quiz { selected = jump } else { proxy.scrollTo(jump, anchor: .top) }
                    self.jump = nil
                }
            }) { grid(paper) }
            .photosPicker(isPresented: $showPhotos, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                if let item { Task { await upload(item, question: uploadQuestion) } }
            }
            .sheet(isPresented: $showCamera) {
                ClassroomCamera { image in
                    showCamera = false
                    if let image { Task { await upload(nil, image: image, question: uploadQuestion) } }
                }.ignoresSafeArea()
            }
        }
        .task {
            while !Task.isCancelled {
                now = .now
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func header(_ paper: RainPaper) -> some View {
        let count = answered(paper)
        let total = paper.questions.reduce(0.0) { $0 + $1.score }
        return VStack(alignment: .leading, spacing: 9) {
            Text(task.title).font(.title3.bold())
            Text(task.course).font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Text("\(paper.questions.count) 题 · 总分 \(total.formatted())")
                Spacer()
                Text((task.kind == .assignment ? "已提交 " : "已答 ") + "\(count)/\(paper.questions.count)")
            }.font(.subheadline)
            ProgressView(value: Double(count), total: Double(paper.questions.count))
            if let deadline = paper.deadline {
                if expired { Text("已截止").foregroundStyle(.red) }
                else {
                    HStack {
                        Label("剩余", systemImage: "clock")
                        Text(timerInterval: now...max(now, deadline), countsDown: true).monospacedDigit()
                    }.font(.footnote)
                }
            }
        }
        .padding().frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func card(_ question: RainQuestion, index: Int, editable: Bool) -> some View {
        let value = answer(question.id)
        let recorded = submittedQuestions[question.id]
        let submittedThis = recorded != nil && recorded == value
        let status = task.kind == .assignment ? (submittedThis ? "已提交" : "未提交") : (value.empty ? "未答" : "已答")
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("第 \(index + 1) 题 · \(question.typeName) · \(question.score.formatted()) 分").font(.subheadline.bold())
                Spacer()
                Text(status).font(.caption.bold())
                    .foregroundStyle((task.kind == .assignment ? submittedThis : !value.empty) ? Color.green : .secondary)
            }
            if !question.shapes.isEmpty {
                canvas(question).disabled(!editable)
            } else if !question.html.isEmpty {
                RainQuestionHTML(html: question.html, base: question.base).id(question.id)
            } else {
                Text("题干暂时无法显示，请打开官方页面查看。").font(.footnote).foregroundStyle(.secondary)
            }
            answerEditor(question).disabled(!editable)
            if task.kind == .assignment {
                if let receipt = receipts[question.id] {
                    Text(receipt).font(.callout).foregroundStyle(.secondary)
                }
                Button(submittedThis ? "已提交" : recorded == nil ? "提交本题" : "重新提交") {
                    Task { await submit(question) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!editable || submittedThis || value.result(for: question, quiz: false) == nil)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private func actions(_ paper: RainPaper, editable: Bool) -> some View {
        VStack(spacing: 8) {
            if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary).lineLimit(4) }
            HStack {
                if task.kind == .quiz {
                    Button("上一题") { selected -= 1 }.disabled(selected == 0)
                    Spacer()
                }
                Button("答题卡", systemImage: "square.grid.3x3") { answerSheet = true }
                if task.kind == .quiz {
                    Spacer()
                    Button("下一题") { selected += 1 }.disabled(selected + 1 >= paper.questions.count)
                }
                if task.kind == .assignment {
                    Spacer()
                    Text("\(answered(paper)) / \(paper.questions.count) 已提交").font(.footnote)
                }
            }
            if task.kind == .quiz && !paper.started && !submitted && !expired && !task.completed {
                Button("开始试卷") { confirm = .start }.buttonStyle(.borderedProminent)
            } else if paper.started {
                HStack {
                    Button(syncing ? "暂存中…" : "暂存答案") { Task { await saveOnServer() } }.buttonStyle(.bordered)
                    Spacer()
                    Button(submitted ? "已交卷" : task.kind == .exam ? "保存并交卷" : "提交试卷") { confirm = .submit }
                        .buttonStyle(.borderedProminent)
                }
                .disabled(!editable || syncing || answered(paper) == 0)
            }
        }
        .disabled(busy)
        .padding(.horizontal).padding(.vertical, 10).background(.regularMaterial)
    }

    private func grid(_ paper: RainPaper) -> some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 52))], spacing: 14) {
                    ForEach(Array(paper.questions.enumerated()), id: \.element.id) { index, item in
                        let done = task.kind == .assignment ? submittedQuestions[item.id] == answer(item.id) : !answer(item.id).empty
                        Button {
                            jump = index
                            answerSheet = false
                        } label: {
                            Text("\(index + 1)").font(.headline)
                                .foregroundStyle(done ? Color.white : Color.primary)
                                .frame(width: 48, height: 48)
                                .background(done ? Color.accentColor : Color.secondary.opacity(0.12), in: Circle())
                                .overlay { if task.kind == .quiz && index == selected { Circle().stroke(Color.accentColor, lineWidth: 2).padding(-3) } }
                        }
                        .accessibilityLabel("第 \(index + 1) 题，" + (done ? "已完成" : "未完成"))
                    }
                }.padding()
            }
            .navigationTitle("答题卡 · \(answered(paper))/\(paper.questions.count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { answerSheet = false } }
        }.presentationDetents([.medium, .large])
    }

    private func toggle(_ option: RainQuestion.Option, in question: RainQuestion) {
        var response = answer(question.id)
        if response.choices.contains(option.id) { response.choices.removeAll { $0 == option.id } }
        else if question.multiple { response.choices.append(option.id) }
        else { response.choices = [option.id] }
        edit(response, question: question.id)
    }

    private func canvas(_ question: RainQuestion) -> some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / question.canvasWidth
            ZStack(alignment: .topLeading) {
                Color.white
                ForEach(Array(question.shapes.enumerated()), id: \.offset) { _, shape in
                    Group {
                        if let image = shape.image {
                            AsyncImage(url: image) { loaded in
                                loaded.resizable().scaledToFit()
                            } placeholder: {
                                Color.gray.opacity(0.12)
                            }
                        } else {
                            Text(shape.text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
                                .font(.system(size: min(26, max(11, shape.height * scale * 0.65))))
                                .foregroundStyle(.black)
                        }
                    }
                    .frame(width: max(1, shape.width * scale), height: max(1, shape.height * scale), alignment: .topLeading)
                    .offset(x: shape.left * scale, y: shape.top * scale)
                }
                ForEach(question.options) { option in
                    if let bounds = option.bounds {
                        let active = answer(question.id).choices.contains(option.id)
                        Button {
                            toggle(option, in: question)
                        } label: {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(active ? Color.blue.opacity(0.14) : Color.clear)
                                .overlay {
                                    if active { RoundedRectangle(cornerRadius: 6).stroke(.blue, lineWidth: 2) }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("选项 " + option.id)
                        .frame(width: bounds.width * scale, height: bounds.height * scale)
                        .offset(x: bounds.minX * scale, y: bounds.minY * scale)
                    }
                }
            }
            .clipped()
        }
        .aspectRatio(question.canvasWidth / question.canvasHeight, contentMode: .fit)
        .accessibilityLabel("试卷题图")
    }

    @ViewBuilder private func answerEditor(_ question: RainQuestion) -> some View {
        if !question.options.isEmpty {
            ForEach(question.options) { option in
                let active = answer(question.id).choices.contains(option.id)
                Button {
                    toggle(option, in: question)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Label(option.id, systemImage: active ? "checkmark.circle.fill" : "circle")
                            .font(.body.weight(.medium)).foregroundStyle(active ? Color.accentColor : .secondary)
                        if !option.html.isEmpty {
                            RainQuestionHTML(html: option.html, base: question.base)
                                .id(question.id + ":" + option.id).allowsHitTesting(false)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(active ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        } else if question.blankCount > 0 {
            ForEach(1...question.blankCount, id: \.self) { index in
                TextField("第 \(index) 空", text: Binding(
                    get: { answer(question.id).blanks[String(index)] ?? "" },
                    set: { text in
                        var response = answer(question.id)
                        response.blanks[String(index)] = text
                        edit(response, question: question.id)
                    }
                ))
                .textFieldStyle(.roundedBorder)
            }
        } else if question.subjective {
            Text("主观题答案").font(.subheadline)
            TextEditor(text: Binding(
                get: { answer(question.id).text },
                set: { text in
                    var response = answer(question.id)
                    response.text = text
                    edit(response, question: question.id)
                }
            ))
            .frame(minHeight: 120).border(.secondary.opacity(0.3))
            if task.kind != .quiz {
                ForEach(answer(question.id).pictures, id: \.self) { picture in
                    HStack {
                        if let url = URL(string: picture) {
                            AsyncImage(url: url) { image in
                                image.resizable().scaledToFit()
                            } placeholder: {
                                ProgressView()
                            }
                            .frame(height: 65)
                        }
                        Button("移除图片", role: .destructive) {
                            var response = answer(question.id)
                            response.pictures.removeAll { $0 == picture }
                            edit(response, question: question.id)
                        }
                    }
                }
                HStack {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button("拍照", systemImage: "camera") {
                            uploadQuestion = question.id
                            showCamera = true
                        }
                    }
                    Button("从相册添加", systemImage: "photo") {
                        uploadQuestion = question.id
                        showPhotos = true
                    }
                }.buttonStyle(.bordered)
            }
        } else {
            Text("此题型可在雨课堂官方页面作答。").foregroundStyle(.secondary)
        }
    }

    private func answer(_ id: String) -> RainAnswer { answers[id] ?? RainAnswer() }

    private func edit(_ answer: RainAnswer, question: String) {
        answers[question] = answer
        if task.kind == .assignment { receipts[question] = nil }
        persist()
        if task.kind == .exam, paper?.started == true, !expired {
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .seconds(2))
                while syncing && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(400)) }
                guard !Task.isCancelled else { return }
                saveTask = nil
                await saveOnServer(automatic: true)
            }
        }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        let service = RainAssessment(api: api, task: task)
        assessment = service
        do {
            let loaded = try await service.load()
            draftURL = await Self.localDraft(api: api, task: task)
            paper = loaded
            restore(loaded)
        } catch {
            report(error)
        }
    }

    private func start() async {
        guard !busy, let initial = paper, let assessment else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            let active = try await assessment.start(initial)
            paper = active
            restore(active)
        } catch {
            report(error)
        }
    }

    private func submit(_ question: RainQuestion) async {
        guard !busy, let assessment else { return }
        busy = true
        defer { busy = false }
        let value = answer(question.id)
        do {
            let status = try await assessment.submit(question: question, answer: value)
            submittedQuestions[question.id] = value
            persist()
            receipts[question.id] = status
            notice = nil
            if let paper, paper.questions.allSatisfy({ submittedQuestions[$0.id] != nil }) {
                await RainReminders.remove(task, api: api)
            }
        } catch { receipts[question.id] = error.toolboxMessage }
    }

    private func saveOnServer(automatic: Bool = false) async {
        guard !busy, !syncing, !submitted, let paper, let assessment,
              paper.questions.contains(where: { answers[$0.id]?.result(for: $0, quiz: task.kind == .quiz) != nil }) else { return }
        syncing = true
        defer { syncing = false }
        let snapshot = answers
        do {
            try await assessment.save(paper: paper, answers: snapshot)
            if !Task.isCancelled { notice = "答案已暂存到雨课堂。" }
        } catch {
            if !Task.isCancelled && !automatic {
                report(error)
            } else if !Task.isCancelled {
                notice = "自动暂存失败，草稿已保留在本机。"
            }
        }
    }

    private func submitPaper() async {
        guard !busy, !syncing, !submitted, let paper, let assessment else { return }
        saveTask?.cancel()
        busy = true
        defer { busy = false }
        do {
            try await assessment.submit(paper: paper, answers: answers)
            submitted = true
            persist([:])
            notice = "雨课堂已确认交卷。"
            await RainReminders.remove(task, api: api)
            NotificationCenter.default.post(name: .rainPaperSubmitted, object: task.id)
        } catch { report(error) }
    }

    private func upload(_ item: PhotosPickerItem?, image: UIImage? = nil, question: String) async {
        guard !busy, let assessment else { return }
        busy = true
        notice = "正在上传答案图片…"
        defer { photo = nil; busy = false }
        do {
            let bytes = try await item?.loadTransferable(type: Data.self)
            let photo = image ?? bytes.flatMap { UIImage(data: $0) }
            guard let jpeg = photo?.jpegData(compressionQuality: 0.7) else {
                throw RainError.response
            }
            let url = try await assessment.upload(jpeg)
            var response = answer(question)
            response.pictures.append(url)
            edit(response, question: question)
            notice = "图片已添加。"
        } catch { report(error) }
    }

    private func restore(_ paper: RainPaper) {
        guard !paper.questions.isEmpty else { return }
        let local: [String: RainAnswer]
        if let draftURL, let data = try? Data(contentsOf: draftURL) {
            local = (try? JSONDecoder().decode([String: RainAnswer].self, from: data)) ?? [:]
        } else {
            local = [:]
        }
        for question in paper.questions {
            let saved = paper.saved[question.id] ?? question.saved
            if task.kind == .assignment && !saved.empty { submittedQuestions[question.id] = saved }
            answers[question.id] = local[question.id] ?? saved
        }
    }

    private func persist(_ snapshot: [String: RainAnswer]? = nil) {
        guard let draftURL else { return }
        let stored = snapshot ?? answers.filter { submittedQuestions[$0.key] != $0.value }
        do {
            try FileManager.default.createDirectory(at: draftURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(stored).write(to: draftURL, options: [.atomic, .completeFileProtection])
        } catch {
            notice = "本机草稿保存失败。"
        }
    }

    private func report(_ error: Error) {
        if case AssessmentFailure.alreadySubmitted = error {
            submitted = true
            persist([:])
            Task { await RainReminders.remove(task, api: api) }
        }
        if !Task.isCancelled { notice = error.toolboxMessage }
    }

    private static func localDraft(api: RainAPI, task: RainTask) async -> URL? {
        guard let namespace = await api.draftNamespace(),
              let storage = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let hash = SHA256.hash(data: Data(task.id.utf8)).map { String(format: "%02x", $0) }.joined()
        return storage.appendingPathComponent("RainDrafts", isDirectory: true)
            .appendingPathComponent(namespace, isDirectory: true).appendingPathComponent(hash + ".json")
    }
}

struct RainQuestionHTML: View {
    let html: String
    let base: URL
    @State private var height: CGFloat = 45

    var body: some View {
        RainHTMLWeb(html: html, base: base, height: $height)
            .frame(height: height)
    }
}

private struct RainHTMLWeb: UIViewRepresentable {
    let html: String
    let base: URL
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.scrollView.isScrollEnabled = false
        web.isOpaque = false
        let coordinator = context.coordinator
        coordinator.observation = web.scrollView.observe(\.contentSize, options: [.new]) { [weak coordinator] scroll, _ in
            let size = scroll.contentSize.height
            DispatchQueue.main.async { coordinator?.height.wrappedValue = max(36, size) }
        }
        return web
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.lastHTML != html || context.coordinator.lastBase != base else { return }
        context.coordinator.lastHTML = html
        context.coordinator.lastBase = base
        webView.loadHTMLString("""
            <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
            <style>html{color-scheme:light dark}body{font:-apple-system-body;margin:0;overflow-wrap:anywhere}
            img,table,svg{max-width:100%;height:auto}p{margin:.2em 0}</style>
            \(html)
            """, baseURL: base)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let height: Binding<CGFloat>
        var observation: NSKeyValueObservation?
        var lastHTML: String?
        var lastBase: URL?
        init(height: Binding<CGFloat>) { self.height = height }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType == .other, action.targetFrame?.isMainFrame == true,
                  action.request.url == lastBase || action.request.url?.absoluteString == "about:blank" else { return .cancel }
            return .allow
        }
    }
}
