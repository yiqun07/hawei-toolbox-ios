import WebKit
import SwiftUI

@main
struct ToolboxApp: App {
    @UIApplicationDelegateAdaptor(VideoAppDelegate.self) private var appDelegate
    @StateObject private var clips = ClipNotificationRoute.shared
    var body: some Scene {
        WindowGroup {
            ToolboxHome().onAppear { ClipTransfer.shared.restore() }
                .sheet(item: $clips.opened) { item in
                    NavigationStack {
                        LocalClipPlayer(files: [item.url], initial: item.url)
                            .toolbar { Button("完成") { clips.opened = nil } }
                    }
                }
        }
    }
}

enum Module: String, CaseIterable, Identifiable {
    case video, wish, behavior, files, seats, teachers, courses, life, rainClassroom, labs, calculators, cloud, community, ideas, mailbox, clubs, mayuan, majors, groups, manual
    var id: Self { self }
    var card: (title: String, detail: String, icon: String, color: Color) {
        switch self {
        case .majors: ("专业评价", "按学院查看就读体验", "graduationcap.fill", .teal)
        case .groups: ("友群广场", "校园群号与二维码", "bubble.left.and.bubble.right.fill", .blue)
        case .manual: ("习思想背诵手册", "窈冥 · 68 道简答题", "book.closed.fill", .red)
        case .clubs: ("社团与竞赛", "活动、招新与资料", "person.3.fill", .indigo)
        case .mayuan: ("马原刷题", "c_kiter · 303 选择题与 84 主观题", "checklist", .pink)
        case .life: ("生活点评", "校园与周边口碑", "mappin.and.ellipse", .orange)
        case .ideas: ("大家来投票", "投票决定下一个功能", "chart.bar.xaxis", .indigo)
        case .mailbox: ("校长信箱", "需连接校园网", "envelope.fill", .teal)
        case .video: ("视频下载", "抖音、快手与 B 站", "film.fill", .pink)
        case .wish: ("许愿盒", "提交功能建议", "gift.fill", .purple)
        case .behavior: ("日常行为分", "记录综测加分", "list.clipboard.fill", .green)
        case .files: ("哈威文件空间", "校园资料与历年真题", "folder.fill", .blue)
        case .seats: ("图书馆预约", "阅览室与座位", "chair.lounge.fill", .teal)
        case .teachers: ("老师评价", "教师评分与讨论", "person.2.fill", .indigo)
        case .courses: ("课程评价", "课程与选课经验", "books.vertical.fill", .orange)
        case .rainClassroom: ("长江雨课堂", "课程 · 课中听课 · 作业提醒", "graduationcap.fill", .blue)
        case .labs: ("大物实验", "实验计算与在线方案对比", "atom", .purple)
        case .calculators: ("实验计算工具", "测量与误差计算", "function", .mint)
        case .cloud: ("实验云存档", "登录与同步实验记录", "icloud.fill", .cyan)
        case .community: ("社区账号", "账号、反馈与管理", "person.crop.circle.fill", .pink)
        }
    }
}

@MainActor
final class FeatureSettings: ObservableObject {
    @Published private(set) var disabled: Set<Module> = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let legacy = defaults.string(forKey: "hiddenHomeModules") ?? ""
        for id in legacy.split(separator: ",") {
            guard let module = Module(rawValue: String(id)), defaults.object(forKey: key(module)) == nil else { continue }
            defaults.set(false, forKey: key(module))
        }
        defaults.removeObject(forKey: "hiddenHomeModules")
        reload()
    }

    private func key(_ module: Module) -> String { "feature." + module.rawValue }
    func reload() {
        disabled = Set(Module.allCases.filter { defaults.object(forKey: key($0)) as? Bool == false })
    }
    func set(_ module: Module, enabled: Bool) {
        defaults.set(enabled, forKey: key(module))
        reload()
    }
}

// Both the list and its children must be values in the same NavigationStack.
// Mixing a destination-based list with value-based children put the child behind the list.
enum ToolboxRoute: Hashable {
    case more
    case titles
    case feature(Module)

    static func availablePath(_ path: [ToolboxRoute], disabled: Set<Module>) -> [ToolboxRoute] {
        Array(path.prefix { route in
            if route == .titles { return !disabled.contains(.community) }
            if case .feature(let module) = route { return !disabled.contains(module) }
            return true
        })
    }
}

struct ToolboxHome: View {
    @AppStorage("appearance") private var appearance = "system"
    private var scheme: ColorScheme? {
        switch appearance {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }
    @StateObject private var community = CommunitySession()
    @StateObject private var features = FeatureSettings()
    @Environment(\.scenePhase) private var scene
    @State private var editing = false
    @State private var path: [ToolboxRoute] = []
    @AppStorage("home.card.order") private var order = HomeLayout.standard
    @State private var managing = false
    @AppStorage("home.compact") private var compact = false
    @AppStorage("home.voteButton") private var voteButton = true
    @State private var bulletin: ToolboxBulletin?
    @State private var releaseTag: String?
    @Environment(\.openURL) private var openURL
    @State private var rainTab = "课程"
    @AppStorage("cards.notice.340") private var newSeen = false
    @AppStorage("cards.recommend.ideas") private var recommend = true
    private var newCards: [Module] { [Module.majors, .groups, .manual].filter { !features.disabled.contains($0) && !visible.contains($0) } }
    private var pollBadges: Bool { scene == .active && community.signedIn && !features.disabled.contains(.community) }
    private var visible: [Module] { HomeLayout.cards(order, compact: compact).filter { !features.disabled.contains($0) } }


    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                if !newSeen && !newCards.isEmpty {
                    HStack {
                        Text("新增 " + newCards.map { $0.card.title }.joined(separator: "、")).font(.subheadline)
                        Spacer()
                        Button("去看看") { newSeen = true; path.append(.more) }
                        Button("关闭提示", systemImage: "xmark") { newSeen = true }.labelStyle(.iconOnly).padding(.leading, 4)
                    }.padding(14).background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
                }
                if !features.disabled.contains(.rainClassroom) {
                    RainHomeStatus { live in
                        rainTab = live ? "正在上课" : "作业"
                        path.append(.feature(.rainClassroom))
                    }
                }
                VStack(spacing: 12) {
                    ForEach(HomeLayout.rows(visible, compact: compact), id: \.self) { row in
                        HStack(spacing: 12) {
                            ForEach(row) { module in homeCard(module) }
                            if row.count == 1, let only = row.first, HomeLayout.weight(only, compact: compact) == 1 {
                                Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                            }
                        }
                    }
                }
                NavigationLink("更多功能", value: ToolboxRoute.more)
                    .accessibilityIdentifier("home.more")
                    .padding()
                if visible.isEmpty {
                    ContentUnavailableView { Label("首页还没有功能卡", systemImage: "square.grid.2x2") }
                        description: { EmptyView() } actions: {
                            if HomeLayout.selectable.allSatisfy(features.disabled.contains) {
                                Button("打开系统设置") { openToolboxSystemSettings() }
                            } else { Button("编辑首页卡片") { managing = true } }
                        }
                }
                if recommend && !features.disabled.contains(.ideas) && !visible.contains(.ideas) && newSeen {
                    HStack {
                        NavigationLink(value: ToolboxRoute.feature(.ideas)) {
                            HomeCardIcon(module: .ideas, size: 36)
                            VStack(alignment: .leading) {
                                Text("推荐 · 大家来投票").font(.headline)
                                Text("投票决定下一个功能").font(.caption).foregroundStyle(.secondary)
                            }
                            CountDot(value: community.openVotes)
                        }.buttonStyle(.plain)
                        Spacer()
                        Button("关闭推荐", systemImage: "xmark") { recommend = false }.labelStyle(.iconOnly)
                    }.padding().background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                }
                Link("项目源码与许可", destination: URL(string: "https://github.com/jumaoQAQ/hitwh-toolbox")!)
                    .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 20)
                if voteButton && !features.disabled.contains(.ideas) { Color.clear.frame(height: 54) }
            }
            .overlay(alignment: .bottomTrailing) {
                if voteButton && !features.disabled.contains(.ideas) {
                    NavigationLink(value: ToolboxRoute.feature(.ideas)) {
                        Label("投票", systemImage: "chart.bar.fill").font(.subheadline.bold())
                            .padding(.horizontal, 16).frame(minHeight: 46).background(.tint, in: Capsule())
                            .foregroundStyle(.white).overlay(alignment: .topTrailing) { CountDot(value: community.openVotes) }
                    }.buttonStyle(.plain).padding(.bottom, 10)
                }
            }
            .onAppear { rainTab = "课程" }
            .padding(.horizontal, 16)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("哈威工具箱")
            .sheet(isPresented: $managing) { HomeEditor(order: $order) }
            .toolbar {
                Button("编辑") { managing = true }
                Button { editing = true } label: {
                    Label("设置", systemImage: "gearshape")
                        .overlay(alignment: .topTrailing) {
                            if !features.disabled.contains(.community), community.attention > 0 {
                                Circle().fill(.red).frame(width: 8, height: 8).accessibilityHidden(true)
                            }
                        }
                }
                .accessibilityIdentifier("home.settings")
            }
            .sheet(isPresented: $editing) {
                ToolboxSettings().preferredColorScheme(scheme)
            }
            .navigationDestination(for: ToolboxRoute.self) { route in
                switch route {
                case .titles:
                    CommunityTitles()
                case .more:
                    List {
                        ForEach(HomeLayout.selectable.filter { !features.disabled.contains($0) }) { item in
                            NavigationLink(value: ToolboxRoute.feature(item)) {
                                HStack {
                                    Label(item.card.title, systemImage: item.card.icon)
                                    NewCardLabel(module: item)
                                    Spacer()
                                    CountDot(value: count(item))
                                }
                            }
                            .accessibilityIdentifier("more." + item.rawValue)
                        }
                        Button("编辑首页卡片") { managing = true }
                    }
                    .navigationTitle("更多功能")
                case .feature(let module):
                    destination(module)
                        .modifier(ModuleSharing(module: module))
                        .onAppear {
                            if module == .majors || module == .groups || module == .manual {
                                UserDefaults.standard.set(true, forKey: "cards.seen." + module.rawValue)
                            }
                        }
                }
            }
        }
        .preferredColorScheme(scheme)
        .environmentObject(features)
        .onChange(of: scene) { _, phase in
            if phase == .active { features.reload() }
        }
        .onChange(of: features.disabled) { _, disabled in
            let available = ToolboxRoute.availablePath(path, disabled: disabled)
            if available != path { path = available }
        }
        .environmentObject(community)
        .task { try? await community.refresh() }
        .task {
            if let tag = await IOSRelease.check() { releaseTag = tag }
        }
        .alert("有新的 iOS 正式版", isPresented: Binding(get: {
            releaseTag != nil && bulletin == nil && path.isEmpty && !managing
        },set:{ if !$0 { releaseTag = nil } }),presenting:releaseTag) { tag in
            Button("查看下载") {
                openURL(URL(string:"https://github.com/yiqun07/hawei-toolbox-ios/releases/tag/" + tag)!)
            }
            Button("稍后",role:.cancel) {}
        } message: { tag in
            Text("哈威工具箱 \(tag) 已发布。请在 GitHub 核对 SHA-256 后自行签名安装。")
        }
        .task(id: scene == .active) {
            while scene == .active && !Task.isCancelled {
                if let message = await ToolboxBulletin.latest(), !Task.isCancelled { bulletin = message }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .sheet(item: $bulletin) { item in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(item.title).font(.title2.bold())
                        Text(item.body).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .navigationTitle("公告").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("知道了") { bulletin = nil } }
            }.presentationDetents([.medium, .large])
             .onDisappear { UserDefaults.standard.set(item.id, forKey: "notice.lastID") }
        }
        .task(id: "\(pollBadges)-\(community.storageAccount)-\(community.admin)") {
            guard pollBadges else { return }
            while !Task.isCancelled {
                await community.updateBadges()
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
            }
        }
        .task(id: "\(scene == .active)-\(community.storageAccount)-\(features.disabled.contains(.ideas))") {
            guard scene == .active, community.signedIn, !features.disabled.contains(.ideas),
                  let result = try? await community.request("/api/ideas"), !Task.isCancelled else { return }
            community.openVotes = result.rows("ideas").compactMap(CommunityIdea.init).filter(\.canVote).count
        }
    }

    @ViewBuilder
    private func destination(_ module: Module) -> some View {
        if features.disabled.contains(module) {
            Text("此功能已关闭")
        } else {
            switch module {
            case .majors: MajorReviews().id(community.storageAccount)
            case .groups: FriendGroups().id(community.storageAccount)
            case .manual: StudyManual()
            case .clubs: ClubHub().id(community.storageAccount)
            case .mayuan: CampusBrowser(title: "马原刷题", url: CommunityHost.root.appending(path: "mayuan/"))
            case .life: LifeList()
            case .ideas: IdeaPage()
            case .mailbox: CampusBrowser(title: "校长信箱", url: URL(string: "https://box.hitwh.edu.cn/")!)
            case .video: VideoDownloads()
            case .behavior: BehaviorRecords()
            case .wish: CommunityEditor(action: .suggestion)
            case .files: CampusBrowser(title: "哈威文件空间", url: URL(string: "https://hitwh.space")!)
            case .seats: LibraryReservation()
            case .teachers, .courses: NativeReviews(kind: ReviewKind(teacher: module == .teachers))
            case .rainClassroom: RainClassroom(initial: rainTab)
            case .community: NativeCommunity()
            case .cloud: LabCloudView(account: community.storageAccount).id(community.storageAccount)
            case .labs, .calculators:
                if community.storageAccount == "pending" {
                    Text("请先在设置中刷新社区登录信息。")
                } else {
                    ModulePage(account: community.storageAccount, module: module,
                               labs: !features.disabled.contains(.labs), tools: !features.disabled.contains(.calculators))
                        .id(community.storageAccount + features.disabled.map(\.rawValue).sorted().joined())
                        .navigationTitle(module.card.title).navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            if module == .labs {
                                NavigationLink("在线版 · 28 项") {
                                    CampusBrowser(title: "实验与方案对比", url: CommunityHost.root.appending(path: "lab.html"))
                                }
                            }
                        }
                }
            }
        }
    }

    private func count(_ module: Module) -> Int {
        module == .ideas ? community.openVotes : 0
    }

    private func homeCard(_ module: Module) -> some View {
        let big = HomeLayout.weight(module, compact: compact) == 2
        return NavigationLink(value: ToolboxRoute.feature(module)) {
            VStack(alignment: .leading, spacing: big ? 8 : 4) {
                HStack {
                    HomeCardIcon(module: module, size: big ? 44 : 34)
                    Spacer()
                    CountDot(value: count(module))
                }
                Text(module.card.title).font(.headline)
                Text(module.card.detail).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: big ? 94 : 68, alignment: .leading)
            .padding(big ? 16 : 12)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 19))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home." + module.rawValue)
        .contextMenu { Button("关闭功能", systemImage: "eye.slash") { features.set(module, enabled: false) } }
    }

}

@MainActor
private func openToolboxSystemSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
}

struct ToolboxSettings: View {
    @EnvironmentObject private var features: FeatureSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if features.disabled.contains(.community) {
                    Form {
                        Section("社区账号") {
                            Text("社区功能已在系统设置中关闭。").foregroundStyle(.secondary)
                        }
                        ToolboxSettingsSections()
                    }
                } else {
                    NativeCommunity(inSettings: true)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

struct ToolboxSettingsSections: View {
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("cards.recommend.ideas") private var recommend = true

    var body: some View {
        Section("其他账号") {
            NavigationLink("雨课堂账号") { RainAccountSettings() }
        }
        Section("通用") {
            NavigationLink("首页与偏好设置") { HomePreferences() }
            Toggle("显示投票推荐", isOn: $recommend)
            NavigationLink("下载管理") { CampusDownloads() }
            NavigationLink("支持作者") { SupportAuthor() }
            NavigationLink("检查更新") { ToolboxUpdateCheck() }
            NavigationLink("关于与致谢") { ToolboxCredits() }
        }
        Section("隐私与条款") { CommunityTermsLinks() }
        Section("显示设置") {
            Picker("显示模式", selection: $appearance) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }
        }
        Section {
            Button("打开系统设置") { openToolboxSystemSettings() }
            Button("通知权限") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
            }
            LabeledContent("后台 App 刷新", value: UIApplication.shared.backgroundRefreshStatus == .available ? "可用" : "受限或已关闭")
        }
    }
}

@MainActor
private final class LabArchive: NSObject, ObservableObject, WKNavigationDelegate {
    let web: WKWebView
    private let account: String
    @Published var pages: [String: String] = [:]
    @Published var message = ""
    init(account: String) {
        self.account = account
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: labAccountScript(account), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        if let file = Bundle.main.url(forResource: "lab", withExtension: "html", subdirectory: "Web") {
            web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task {
            do {
                pages = try await web.evaluateJavaScript("""
                    Object.fromEntries([...document.querySelectorAll('.page')].filter(p => p.id !== 'home' && p.querySelector('input,select,textarea')).map(p =>
                    [p.id, p.querySelector('h2')?.childNodes[0]?.textContent?.trim() || p.id]))
                    """) as? [String: String] ?? [:]
            } catch { message = error.toolboxMessage }
        }
    }
    func transfer(_ page: String, upload: Bool, session: CommunitySession) async throws {
        guard account != "pending", session.storageAccount == account else { throw AssessmentFailure.message("请先刷新社区登录信息。") }
        let key = "exp." + page
        let cloud = try await session.request("/api/data")
        guard session.storageAccount == account else { throw RainError.signIn }
        if upload {
            let value = try await web.callAsyncJavaScript("dwDoSave(); return JSON.stringify(dwState[pid])",
                arguments: ["pid":page], in: nil, contentWorld: .page)
            guard let value = value as? String else { throw RainError.response }
            let item: RainJSON = ["kind":"exp", "key":key, "value":value, "rev":1,
                                  "updated_at": (cloud["server_time"] as? Int ?? Int(Date().timeIntervalSince1970 * 1000)) + 1]
            guard session.storageAccount == account else { throw RainError.signIn }
            let result = try await session.request("/api/data", "PUT", ["items":[item]])
            guard result.rows("items").first?.text("value") == value else {
                throw AssessmentFailure.message("云端已有更新的版本，请重新核对。")
            }
        } else {
            guard let item = cloud.rows("items").first(where: { $0.text("key") == key && $0.text("kind") == "exp" }) else { throw AssessmentFailure.message("这个实验还没有云存档。") }
            _ = try await web.callAsyncJavaScript("""
                const values = JSON.parse(value);
                if (!values || typeof values !== 'object' || Array.isArray(values)) throw Error('存档格式有误');
                document.getElementById(pid)?.querySelectorAll('input,textarea,select').forEach(el => {
                    if (['button','submit','reset'].includes(el.type)) return;
                    if (el.tagName === 'SELECT') [...el.options].forEach(o => o.selected = o.defaultSelected);
                    else if (['checkbox','radio'].includes(el.type)) el.checked = el.defaultChecked;
                    else el.value = el.defaultValue;
                });
                dwState[pid] = values;
                localStorage.setItem(DW_STATE_KEY, JSON.stringify(dwState));
                dwRestore(); return true;
                """, arguments: ["pid":page,"value":item["deleted"] as? Bool == true || item.text("deleted") == "1" ? "{}" : item.text("value")], in: nil, contentWorld: .page)
        }
    }
}

private struct LabCloudView: View {
    @EnvironmentObject private var session: CommunitySession
    @StateObject private var archive: LabArchive
    init(account: String) { _archive = StateObject(wrappedValue: LabArchive(account: account)) }
    @State private var selected = "wheatstone"
    @State private var action: String?
    @State private var busy = false
    var body: some View {
        Form {
            if session.signedIn {
                Section {
                    Picker("实验项目", selection: $selected) {
                        ForEach(archive.pages.keys.sorted(), id: \.self) { key in Text(archive.pages[key] ?? key).tag(key) }
                    }
                    Button("备份到云端") { action = "备份到云端" }
                    Button("从云端恢复") { action = "从云端恢复" }
                }.disabled(busy || archive.pages[selected] == nil)
                if busy { ProgressView() }
                if !archive.message.isEmpty { Text(archive.message) }
            } else { CommunityAccountLink(title: "登录社区账号") }
        }
        .navigationTitle("实验云存档")
        .confirmationDialog(action ?? "", isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } })) {
            if let action {
                Button(action) {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await archive.transfer(selected, upload: action == "备份到云端", session: session)
                            archive.message = action == "备份到云端" ? "已备份到云端" : "已恢复到本机实验页"
                        } catch { archive.message = error.toolboxMessage }
                    }
                }
            }
        } message: {
            Text(action == "备份到云端" ? "将用本机数据更新所选实验的云存档。" : "将用云存档替换所选实验的本机数据。")
        }
    }
}

private struct ModulePage: UIViewRepresentable {
    let account: String
    let module: Module
    let labs: Bool
    let tools: Bool
    func makeCoordinator() -> Coordinator { Coordinator(module: module, labs: labs, tools: tools) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: labAccountScript(account), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        if let file = Bundle.main.url(forResource: "lab", withExtension: "html", subdirectory: "Web") {
            web.loadFileURL(file, allowingReadAccessTo: file.deletingLastPathComponent())
        }
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private func presenter(for web: WKWebView) -> UIViewController? {
            var view = web.window?.rootViewController
            while let next = view?.presentedViewController { view = next }
            return view
        }
        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            guard let view = presenter(for: webView) else { completionHandler(false); return }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
            view.present(alert, animated: true)
        }
        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            guard let view = presenter(for: webView) else { completionHandler(); return }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
            view.present(alert, animated: true)
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.shouldPerformDownload, webView.url?.isFileURL == true,
               let url = action.request.url, url.absoluteString.hasPrefix("data:image/png;base64,"),
               let data = Data(base64Encoded: String(url.absoluteString.dropFirst(22))),
               let image = UIImage(data: data), let view = presenter(for: webView) {
                decisionHandler(.cancel)
                let share = UIActivityViewController(activityItems: [image], applicationActivities: nil)
                share.popoverPresentationController?.sourceView = webView
                share.popoverPresentationController?.sourceRect = CGRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 1, height: 1)
                view.present(share, animated: true)
            } else { decisionHandler(.allow) }
        }

        let module: Module
        let labs: Bool
        let tools: Bool
        init(module: Module, labs: Bool, tools: Bool) {
            self.module = module
            self.labs = labs
            self.tools = tools
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if webView.url?.isFileURL == true {
                let script = #"""
                    const isTool = id => id === 'tools' || id === 'average';
                    const permitted = id => isTool(id) ? tools : labs;
                    const original = window.showPage;
                    window.showPage = function (id) {
                        return original.call(this, permitted(id) ? id : (labs ? 'home' : 'tools'));
                    };
                    document.querySelectorAll('[onclick]').forEach(el => {
                        const match = el.getAttribute('onclick').match(/^showPage\(['"]([^'"]+)['"]\)/);
                        if (match && !permitted(match[1])) el.style.display = 'none';
                    });
                    window.showPage(initial);
                    return true;
                    """#
                webView.callAsyncJavaScript(script, arguments: ["labs": labs, "tools": tools,
                    "initial": module == .calculators ? "tools" : "home"], in: nil, in: .page, completionHandler: nil)

            }
        }
    }
}

enum CommunityAction: String, CaseIterable, Identifiable {
    case profile = "修改昵称"
    case feedback = "意见反馈"
    case suggestion = "许愿盒"

    var id: Self { self }

    var prompt: String {
        switch self {
        case .profile: "新昵称"
        case .feedback: "请描述你遇到的问题或建议"
        case .suggestion: "你希望增加什么功能？"
        }
    }

    var prefix: String { self == .suggestion ? "【许愿】" : "" }
    var limit: Int { 500 - prefix.utf16.count }
    func cleaned(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    func canSubmit(_ text: String, imageCount: Int = 0) -> Bool {
        let body = cleaned(text)
        if self == .profile { return !body.isEmpty && imageCount == 0 }
        return (0...3).contains(imageCount) && (!body.isEmpty || imageCount > 0) && body.utf16.count <= limit
    }
}

extension CommunitySession {
    func submitFeedback(action: CommunityAction, text: String, images: [Data] = []) async throws {
        guard signedIn else { throw AssessmentFailure.message("请先登录社区账号。") }
        guard action != .profile, action.canSubmit(text, imageCount: images.count), images.allSatisfy({ !$0.isEmpty && $0.count <= 880640 }) else {
            throw AssessmentFailure.message("请填写不超过 \(action.limit) 字的内容或添加最多 3 张图片。")
        }
        var body: RainJSON = ["body": action.prefix + action.cleaned(text), "client": "ios"]
        if !images.isEmpty {
            body["images"] = images.map { ["mime": "image/jpeg", "data": $0.base64EncodedString()] }
        }
        _ = try await request("/api/feedback", "POST", body)
    }
}

// A pushed editor uses the existing navigation stack. Only the account sheet needs its own stack.
struct CommunityEditor: View {
    let action: CommunityAction
    @EnvironmentObject private var session: CommunitySession
    @EnvironmentObject private var features: FeatureSettings
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [String: String] = [:]
    @State private var error: String?
    @State private var sending = false
    @State private var sent = false
    @State private var attachments: [Data] = []
    @State private var processing = false

    var body: some View {
        Group {
            if action == .suggestion && features.disabled.contains(.wish) {
                Text("此功能已关闭")
            } else if !session.signedIn {
                if features.disabled.contains(.community) {
                    ContentUnavailableView("请先开启社区账号", systemImage: "person.crop.circle",
                                           description: Text("在系统设置中开启社区账号，并在工具箱设置页登录后提交愿望。"))
                } else {
                    NativeCommunity()
                }
            } else {
                editor(account: session.storageAccount)
            }
        }
        .interactiveDismissDisabled(sending)
        .onChange(of: session.storageAccount) { _, _ in
            error = nil
            sent = false
            attachments = []
            processing = false
        }
    }

    private func editor(account: String) -> some View {
        let text = Binding(get: { drafts[account] ?? "" }, set: { drafts[account] = $0 })
        let value = text.wrappedValue
        let count = action.cleaned(value).utf16.count
        return Form {
            if action == .profile {
                TextField(action.prompt, text: text)
            } else {
                Section {
                    TextEditor(text: text)
                        .frame(minHeight: 120)
                        .accessibilityLabel(action.prompt)
                } header: {
                    Text(action.prompt)
                } footer: {
                    HStack {
                        if count > action.limit {
                            Text("请减少 \(count - action.limit) 字").foregroundStyle(.red)
                        } else if action == .suggestion {
                            Text("提交后将发送给社区管理员")
                        }
                        Spacer()
                        Text("\(count)/\(action.limit)").monospacedDigit()
                    }
                }
                FeedbackPhotos(images: $attachments, processing: $processing).id(account)
                LabeledContent("联系原作者 · QQ") { Text("3409926706").textSelection(.enabled) }
            }
            if let error { Text(error).foregroundStyle(.red) }
            if sent {
                Label(action == .profile ? "昵称已更新" : "已提交", systemImage: "checkmark.circle")
            }
        }
        .disabled(sending || sent)
        .navigationTitle(action.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(sent ? "完成" : "取消") { dismiss() }.disabled(sending)
            }
            if !sent {
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "提交中…" : "提交") {
                        guard !sending, !sent, !processing, action.canSubmit(value, imageCount: attachments.count) else { return }
                        sending = true
                        error = nil
                        Task {
                            defer { sending = false }
                            guard session.storageAccount == account, session.signedIn else { return }
                            do {
                                if action == .profile {
                                    _ = try await session.request("/api/me/profile", "POST", ["nickname": action.cleaned(value)])
                                    try await session.refresh()
                                } else {
                                    try await session.submitFeedback(action: action, text: value, images: attachments)
                                }
                                guard session.storageAccount == account else { return }
                                sent = true
                            } catch {
                                if session.storageAccount == account { self.error = error.toolboxMessage }
                            }
                        }
                    }
                    .disabled(sending || processing || !action.canSubmit(value, imageCount: attachments.count))
                }
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct LibraryReservation: View {
    var body: some View {
        CampusBrowser(title: "图书馆座位预约", url: URL(string: "https://libspace.hitwh.edu.cn/libseat/#/home")!)
    }
}


private func labAccountScript(_ account: String) -> String {
    let encoded = String(data: try! JSONEncoder().encode(account), encoding: .utf8)!
    return """
    (() => {
      const account = \(encoded);
      const prefix = 'ios.account.' + account + '.';
      const get = Storage.prototype.getItem, set = Storage.prototype.setItem, remove = Storage.prototype.removeItem;
      const scoped = key => key === 'dw_platform_state_v1' || key.startsWith('dw_sync');
      if (account !== 'guest' && account !== 'pending' && !get.call(localStorage, 'ios.legacy.owner')) {
        const old = get.call(localStorage, 'dw_platform_state_v1');
        if (old && !get.call(localStorage, prefix + 'dw_platform_state_v1')) set.call(localStorage, prefix + 'dw_platform_state_v1', old);
        set.call(localStorage, 'ios.legacy.owner', account);
        remove.call(localStorage, 'dw_platform_state_v1');
      }
      Storage.prototype.getItem = function(k) { return get.call(this, scoped(k) ? prefix + k : k); };
      Storage.prototype.setItem = function(k,v) { return set.call(this, scoped(k) ? prefix + k : k,v); };
      Storage.prototype.removeItem = function(k) { return remove.call(this, scoped(k) ? prefix + k : k); };
    })();
    """
}
