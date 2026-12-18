import SwiftUI
import WebKit
import UserNotifications

struct RainClassroom: View {
    private enum Tab: String, CaseIterable {
        case courses = "课程"
        case live = "正在上课"
        case work = "作业"

        var icon: String {
            switch self {
            case .courses: "book.closed.fill"
            case .live: "dot.radiowaves.left.and.right"
            case .work: "checklist"
            }
        }
    }

    @State private var api = RainAPI()
    @StateObject private var agenda = RainAgendaStore()
    @State private var tab: Tab
    init(initial: String = "课程") {
        _tab = State(initialValue: Tab(rawValue: initial) ?? .courses)
    }
    @State private var courses: [RainCourse] = []
    @State private var identity = ""
    @State private var loading = true
    @State private var failure: String?
    @State private var signedIn = false
    @State private var showWebsite = false
    @State private var showLogin = false
    @State private var switchAccount = false
    @State private var showSettings = false
    @State private var initialLoad = true
    @State private var search = ""
    @State private var generation = UUID()

    var body: some View {
        Group {
            if loading && !signedIn {
                ProgressView("正在连接雨课堂")
            } else if !signedIn, let failure {
                ContentUnavailableView {
                    Label("暂时无法同步课程", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重试") { Task { await load() } }.buttonStyle(.borderedProminent)
                    Button("重新登录") { showLogin = true }
                }
            } else if !signedIn {
                RainLogin(api: api, signedIn: { Task { await load() } }, official: { showWebsite = true })
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(signedIn ? (tab == .courses ? "我的课程" : tab.rawValue) : "长江雨课堂")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if initialLoad {
                await load()
                if !Task.isCancelled { initialLoad = false }
            }
        }
        .toolbar {
            if signedIn {
                if tab == .work {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(agenda.pendingOnly ? "显示全部" : "只看未完成") { agenda.pendingOnly.toggle() }
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        Button("设置截止提醒", systemImage: "bell.badge") { showSettings = true }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("打开雨课堂官网", systemImage: "globe") { showWebsite = true }
                        NavigationLink { CampusDownloads() } label: { Label("下载管理", systemImage: "arrow.down.circle") }
                        Button("退出雨课堂", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { switchAccount = true }
                    } label: { Label("更多", systemImage: "ellipsis.circle") }
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            RainReminderSettings(api: api, tasks: agenda.tasks) { agenda.notice = $0 }
        }
        .sheet(isPresented: $showWebsite, onDismiss: reconnect) { RainWebsiteSheet() }
        .sheet(isPresented: $showLogin, onDismiss: reconnect) {
            NavigationStack {
                RainSettingsLogin(api: api)
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showLogin = false }
                    } }
            }
        }
        .confirmationDialog("退出当前雨课堂账号并清除本机的截止提醒？", isPresented: $switchAccount, titleVisibility: .visible) {
            Button("退出并切换账号", role: .destructive) {
                Task {
                    generation = UUID()
                    loading = true
                    tab = .courses
                    reset()
                    await api.signOut()
                    await RainReminders.clear()
                    loading = false
                }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .courses:
            List {
                Section {
                    HStack {
                        Label(identity.isEmpty ? (failure == nil ? "已连接" : "同步失败") : identity, systemImage: "person.crop.circle.fill")
                            .lineLimit(2).foregroundStyle(.secondary)
                        Spacer()
                        Button("换账号") { switchAccount = true }.buttonStyle(.borderless)
                    }.font(.subheadline)
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索课程、老师或班级", text: $search)
                        if !search.isEmpty {
                            Button("清空", systemImage: "xmark.circle.fill") { search = "" }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                }
                if let failure {
                    Section {
                        Text(failure).foregroundStyle(.secondary)
                        Button("重试") { Task { await load() } }
                    }
                } else if loading {
                    ProgressView("正在同步课程")
                } else {
                    let visible = courses.filter { search.isEmpty || "\($0.title) \($0.teacher) \($0.classroom)".localizedCaseInsensitiveContains(search) }
                    if visible.isEmpty {
                        ContentUnavailableView(search.isEmpty ? "暂时没有课程" : "没有匹配的课程", systemImage: "books.vertical")
                    }
                    ForEach(visible) { course in
                        NavigationLink {
                            RainCoursePage(api: api, course: course)
                        } label: {
                            HStack(spacing: 14) {
                                RainAvatar(name: course.teacher, id: course.teacherID, url: course.avatar)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(course.title).font(.headline)
                                    if !course.subtitle.isEmpty {
                                        Text(course.subtitle).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }.padding(.vertical, 7)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await load() }
        case .live:
            LiveLessonList(api: api, login: { showLogin = true }, official: { showWebsite = true },
                           paused: showLogin || showWebsite || loading)
        case .work:
            RainAgenda(api: api, courses: courses, store: agenda)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases, id: \.self) { item in
                let selected = item == tab
                Button {
                    tab = item
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.icon).font(.system(size: 19, weight: .medium)).frame(height: 22)
                        Text(item.rawValue).font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(5).frame(maxWidth: 440)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.09), radius: 10, y: 3)
        .padding(.horizontal, 22).padding(.vertical, 8)
    }

    // Closing either login flow revalidates cookies and rebuilds the current tab.
    // Only explicit logout changes the selected tab.
    private func reconnect() {
        generation = UUID()
        loading = true
        reset()
        Task { await load() }
    }

    private func reset() {
        signedIn = false
        search = ""
        courses = []
        identity = ""
        failure = nil
        agenda.reset()
    }

    private func load() async {
        let id = UUID()
        generation = id
        loading = true
        defer { if generation == id { loading = false } }
        guard await api.draftNamespace() != nil else {
            if generation == id { reset() }
            return
        }
        do {
            let result = try await api.courses()
            do { try await api.syncProfile() }
            catch RainError.signIn { throw RainError.signIn }
            catch { /* Profile labels are optional when courses loaded. */ }
            try Task.checkCancellation()
            guard generation == id else { return }
            identity = [api.profileName, api.school].filter { !$0.isEmpty }.joined(separator: " · ")
            courses = result
            failure = nil
            signedIn = true
            agenda.reset()
            if let account = await api.reminderAccount(), generation == id {
                await RainReminders.clear(except: account)
            }
        } catch {
            guard generation == id, !Task.isCancelled else { return }
            if case RainError.signIn = error {
                reset()
                return
            }
            // A failed refresh can leave an existing session in place. It cannot prove a new login.
            failure = error.toolboxMessage
        }
    }
}

extension RainCourse {
    var subtitle: String { [teacher, classroom].filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct RainAvatar: View {
    let name: String
    let id: String
    let url: URL?
    private var color: Color {
        let palette: [Color] = [.blue, .teal, .orange, .pink, .indigo, .cyan, .brown, .purple]
        let seed = (id.isEmpty ? name : id).utf16.reduce(0) { ($0 * 31 + Int($1)) & 0x7fffffff }
        return palette[seed % palette.count]
    }
    var body: some View {
        ZStack {
            color
            if let first = name.first { Text(String(first).uppercased()).font(.headline).foregroundStyle(.white) }
            else { Image(systemName: "book.fill").foregroundStyle(.white) }
            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
            }
        }
        .frame(width: 44, height: 44).clipShape(Circle()).accessibilityHidden(true)
    }
}

private struct RainCoursePage: View {
    let api: RainAPI
    let course: RainCourse
    @State private var chapters: [RainChapter] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var website = false

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    RainAvatar(name: course.teacher, id: course.teacherID, url: course.avatar)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(course.title).font(.title3.bold())
                        if !course.teacher.isEmpty { Text(course.teacher).foregroundStyle(.secondary) }
                    }
                }.padding(.vertical, 8)
                if !course.classroom.isEmpty { LabeledContent("班级", value: course.classroom) }
                if !course.sku.isEmpty { LabeledContent("课程号", value: course.sku) }
            }
            Section("继续学习") {
                NavigationLink { RainLessons(api: api, course: course) } label: {
                    Label("查看课件", systemImage: "rectangle.on.rectangle")
                }
                Button("在雨课堂继续学习", systemImage: "globe") { website = true }
            }
            if loading { ProgressView("正在加载课程章节") }
            else if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("重试") { Task { await load() } }
            } else {
                ForEach(chapters.filter { !$0.tasks.isEmpty }) { chapter in
                    Section(chapter.title.isEmpty ? "课程内容" : chapter.title) {
                        ForEach(chapter.tasks) { task in
                            if task.kind == .lesson {
                                NavigationLink { RainLessons(api: api, course: course) } label: { RainTaskRow(task: task) }
                            } else {
                                RainTaskLink(api: api, task: task)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("课程详情").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $website) { RainWebsiteSheet() }
        .task { if loading { await load() } }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            chapters = try await api.chapters(course)
            failure = nil
        } catch {
            if !Task.isCancelled { failure = error.toolboxMessage }
        }
    }
}

struct RainWebsiteSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RainOfficialWebsite()
                .navigationTitle("长江雨课堂")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}

private struct RainOfficialWebsite: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: RainAPI.website))
        return web
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if action.targetFrame?.isMainFrame == false { return .allow }
            if url.absoluteString == "about:blank" { return .allow }
            if Self.official(url) { return .allow }
            if action.navigationType == .linkActivated, ["https", "weixin"].contains(url.scheme ?? "") {
                await UIApplication.shared.open(url)
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, Self.official(url) { webView.load(action.request) }
            return nil
        }

        private static func official(_ url: URL) -> Bool {
            guard url.scheme == "https", let host = url.host else { return false }
            return ["yuketang.cn", "xuetangx.com"].contains { host == $0 || host.hasSuffix("." + $0) }
                || host == "open.weixin.qq.com"
        }
    }
}

struct RainAccountSettings: View {
    @State private var website = false
    @State private var confirm = false
    @State private var session = false
    @State private var name = ""
    @State private var api = RainAPI()
    var body: some View {
        Form {
            if session { LabeledContent("当前账号", value: name.isEmpty ? "已连接" : name) }
            else {
                NavigationLink("手机号登录") {
                    RainSettingsLogin(api: api)
                }
            }
            Button("打开官方账号页面") { website = true }
            if session {
                Button("退出雨课堂", role: .destructive) { confirm = true }
            }
        }
        .navigationTitle("雨课堂账号")
        .task(id: website) {
            guard !website else { return }
            session = await api.draftNamespace() != nil
            if session {
                try? await api.syncProfile()
                name = [api.profileName, api.school].filter { !$0.isEmpty }.joined(separator: " · ")
            }
        }
        .sheet(isPresented: $website) { RainWebsiteSheet() }
        .confirmationDialog("退出雨课堂并清除待办提醒？", isPresented: $confirm) {
            Button("退出并清除提醒", role: .destructive) {
                Task {
                    await api.signOut()
                    await RainReminders.clear()
                    session = await api.draftNamespace() != nil
                }
            }
        }
    }
}



private struct RainSettingsLogin: View {
    let api: RainAPI
    @Environment(\.dismiss) private var dismiss
    @State private var website = false
    var body: some View {
        RainLogin(api: api, signedIn: { dismiss() }, official: { website = true })
            .navigationTitle("登录雨课堂")
            .sheet(isPresented: $website, onDismiss: {
                Task { if await api.draftNamespace() != nil { dismiss() } }
            }) { RainWebsiteSheet() }
    }
}
