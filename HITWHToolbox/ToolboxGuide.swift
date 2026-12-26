import SwiftUI

struct ToolboxGuide: View {
    var body: some View {
        List {
            Section("首页与账号") {
                Text("轻点首页的「编辑」可添加、隐藏或拖动卡片。仍可从「更多功能」打开已启用的功能。")
                Text("打开「设置」即可管理社区账号。雨课堂账号在下方的「其他账号」中，功能开关可在 iOS 系统设置中调整。")
            }
            Section("如何切换社区账号？") {
                Text("在「设置」顶部轻点「添加第二个账号」，登录后点备用账号旁的「切换」即可换回。点旁边的更多按钮可从本机移除备用账号。退出当前账号不会自动登录另一个账号。")
            }
            Section("怎么修改评价？") {
                Text("登录社区后可直接点列表中的星星，原评论会保留。打开老师或课程详情，可分项打分、上传表情或修改评价。")
            }
            Section("专业评价和友群广场在哪里？") {
                Text("打开「更多功能」可按学院查找专业，或搜索校园群名称和群号。轻点群二维码可放大并分享。")
            }
            Section("背诵手册如何安排复习？") {
                Text("今天会先显示到期的题目，再显示新题。自测时选择「没想起」会在 10 分钟后重练，选择「不完整」会在 1 小时后重练。选「能复述」后，复习间隔从 1 天逐步延长至 30 天。")
            }
            Section("如何佩戴称号？") {
                Text("打开「设置 → 我的称号」，选中已拥有的称号并轻点「佩戴」。兑换不会自动佩戴。")
            }
            Section("清空消息会删除私信吗？") {
                Text("只清空通知。进入「消息 → 管理员私信」仍可查看会话。管理员发来消息后才能回复。")
            }
            Section("如何导出课件？") {
                Text("在雨课堂打开课件列表，选择「批量导出」。点左边预览，点右侧圆圈勾选。动态签到请使用微信扫描老师展示的二维码。")
            }
        }.navigationTitle("使用说明与常见问题").navigationBarTitleDisplayMode(.inline)
    }
}

struct ToolboxChanges: View {
    var body: some View {
        List {
            Section("2.12.2 · 构建 27") {
                Text("设置首页直接展示社区账号、快捷切换、消息、评价和称号。移除社区账号功能卡及设置内的功能开关和数据管理分组，显示设置移至下方。")
            }
            Section("2.12.2 · 构建 26") {
                Text("社区账号支持双账号快捷切换。切换前核对账号身份，切换后更新称号、贡献值、消息和管理入口。")
            }
            Section("2.12.2 · 构建 25") {
                Text("恢复运营管理员本人的老师与课程评价，新增称号管理、投票贡献和个人排名。")
                Text("支持私信、清空通知、成员分页与称号提醒。优化雨课堂进入方式与批量导出。")
                Text("冷却曲线纵轴改用电压单位，设置中增加更新入口。")
            }
            Section("2.9.3 · 构建 24") {
                Text("生活点评增加醒目的收藏入口，按分类确定校内或校外。社区账号显示编号和个人称号。")
            }
            Section("2.9.3 · 构建 23") {
                Text("上线生活点评与运营管理，支持图文点评、举报和收藏。")
            }
        }.navigationTitle("更新日志").navigationBarTitleDisplayMode(.inline)
    }
}

struct ToolboxUpdateCheck: View {
    var body: some View {
        List {
            Section("本机") {
                LabeledContent("iOS 版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                LabeledContent("构建号", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")
            }
            Section {
                Link("查看最新 iOS 测试包", destination: URL(string: "https://github.com/yiqun07/hawei-toolbox-ios/releases")!)
            } footer: {
                Text("在 Releases 页面选择版本，在 Assets 中下载 .ipa 文件。未签名安装包需要自行签名。")
            }
        }.navigationTitle("检查更新").navigationBarTitleDisplayMode(.inline)
    }
}

struct ToolboxBulletin: Identifiable {
    let id: String
    let title: String
    let body: String

    init?(_ json: RainJSON, seen: String) {
        let key = json.text("id")
        let text = json.text("body").trimmingCharacters(in: .whitespacesAndNewlines)
        guard json.flag("enabled"), !key.isEmpty, key != seen, !text.isEmpty else { return nil }
        id = key
        title = json.text("title").isEmpty ? "校园公告" : json.text("title")
        body = text
    }

    static func latest() async -> Self? {
        let minute = Int(Date().timeIntervalSince1970 / 60)
        guard let url = URL(string:"announcement.json?t=\(minute)", relativeTo:CommunityHost.root)?.absoluteURL,
              let (bytes, response) = try? await URLSession.shared.data(for: URLRequest(url:url, timeoutInterval:10)),
              response.url?.host == url.host, response.url?.scheme == "https",
              (response as? HTTPURLResponse)?.statusCode == 200, bytes.count < 65536,
              let row = try? JSONSerialization.jsonObject(with: bytes) as? RainJSON else { return nil }
        return Self(row, seen:UserDefaults.standard.string(forKey:"notice.lastID") ?? "")
    }

    static func payload(_ title: String, _ body: String) -> RainJSON? {
        let name = title.trimmingCharacters(in:.whitespacesAndNewlines)
        let text = body.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (2...80).contains(name.utf16.count), (1...3000).contains(text.utf16.count) else { return nil }
        return ["action":"send","title":name,"body":text]
    }
}

struct BulletinEditor: View {
    @EnvironmentObject private var session: CommunitySession
    @State private var title = ""
    @State private var bodyText = ""
    @State private var status = ""
    @State private var active = false
    @State private var busy = false
    @State private var confirming = false
    @State private var closing = false

    var body: some View {
        Form {
            if session.admin {
                if busy { ProgressView() }
                if !status.isEmpty { Text(status).font(.subheadline) }
                Section("全局公告") {
                    TextField("标题（2～80 字）",text:$title,axis:.vertical)
                    TextField("正文（最多 3000 字）",text:$bodyText,axis:.vertical).lineLimit(5...15)
                    Button("发布公告") { closing = false; confirming = true }
                        .disabled(ToolboxBulletin.payload(title,bodyText) == nil)
                    if active {
                        Button("关闭当前公告",role:.destructive) { closing = true; confirming = true }
                    }
                }
            } else { Text("当前账号无权发布公告。") }
        }.navigationTitle("发公告").disabled(busy)
        .task { await update(nil) }
        .confirmationDialog(closing ? "关闭当前全局公告？" : "覆盖当前公告并发布给所有用户？",
                            isPresented:$confirming,titleVisibility:.visible) {
            Button(closing ? "关闭公告" : "确认发布",role:.destructive) {
                let payload = closing ? ["action":"disable"] : ToolboxBulletin.payload(title,bodyText)
                if let payload { Task { await update(payload) } }
            }
        }
    }

    private func update(_ payload: RainJSON?) async {
        guard session.admin, !busy else { return }
        busy = true; defer { busy = false }
        do {
            if let payload {
                _ = try await session.request("/api/staff/announcement","POST",payload)
                active = payload.text("action") == "send"
                status = active ? "公告已发布" : "公告已关闭"
            } else {
                let current = try await session.request("/api/announcement")
                let row = current["announcement"] == nil ? current : current.object("announcement")
                active = row.flag("enabled") && !row.text("id").isEmpty
                title = row.text("title"); bodyText = row.text("body")
                status = active ? "公告正在展示" : "暂无启用的公告"
            }
        } catch { status = error.toolboxMessage }
    }
}

struct CommunityTermsLinks: View {
    var body: some View {
        NavigationLink("用户协议") { CommunityTerms(privacy:false) }
        NavigationLink("隐私政策") { CommunityTerms(privacy:true) }
    }
}

struct CommunityTerms: View {
    let privacy: Bool
    var body: some View {
        List {
            Section("关于本应用") {
                Text("哈威工具箱是个人开发的非官方校园工具。社区与网页版共用账号，可从设置中的意见反馈联系维护者。")
            }
            if privacy {
                Section("账号与社区") {
                    Text("社区服务位于 jumaoqaq.cn。登录、注册、绑定和重设密码时，按所选方式发送昵称、校园邮箱、验证码或社区密码。注册页会将昵称发给社区检查可用性。此 App 只在本机钥匙串保存登录凭证，不保存密码。社区服务处理账号编号、登录与使用记录、贡献值、称号、评价、投票、收藏、消息和上传的内容。")
                    Text("公开评价可能展示头像、昵称、编号和称号。管理员及运营管理员可按选项查看投票人。请勿在图片和文字中暴露个人信息。")
                }
                Section("设备和第三方服务") {
                    Text("本机会保存设置、消息缓存、下载、实验记录与草稿。使用相关功能时，应用会请求所需的相机、照片或通知权限。可以在系统设置中调整权限。")
                    Text("应用向项目网站读取公告，向 GitHub 查询 iOS 正式版本信息。访问学校、雨课堂、文件及视频服务时，请求由相应平台处理。网页登录状态由系统网页组件管理。")
                }
                Section("管理个人信息") {
                    Text("可以修改昵称和头像，移除本机登录，或输入当前密码注销社区账号。注销后个人社区内容会按服务端规则清理，公共条目可匿名保留。退出或注销社区账号不会清除其他平台的登录与本地下载。")
                }
            } else {
                Section("使用约定") {
                    Text("仅使用本人有权使用的账号和内容，妥善保管登录信息。不得冒用身份、批量刷票、干扰服务或规避学校的认证与签到要求。")
                    Text("对发表的文字与图片负责。尊重他人的隐私与知识产权，不发布侮辱、骚扰、虚假或侵权内容。违规内容可能被处理，账号使用可能受到限制。")
                }
                Section("课程与数据") {
                    Text("课表、提醒和学习工具仅作辅助。请遵守课堂规则，核对提交内容与截止时间，以官方平台记录为准。重要文件请另行备份。")
                }
            }
        }.navigationTitle(privacy ? "隐私政策" : "用户协议").navigationBarTitleDisplayMode(.inline)
    }
}

struct CommunityConsent: View {
    @Binding var agreed: Bool
    var body: some View {
        Toggle("我已阅读并同意以下条款",isOn:$agreed)
        CommunityTermsLinks()
    }
}

struct DeleteCommunityAccount: View {
    @EnvironmentObject private var session: CommunitySession
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirm = false
    @State private var busy = false
    @State private var failure: String?
    let account: String
    var body: some View {
        Form {
            Section {
                LabeledContent("当前账号",value:session.user.text("nickname") + (session.communityNumber ?? ""))
                Text("注销不可恢复。该账号的评价、回复、头像、收藏、投票、消息、称号与上传的图片等将被清理。添加的老师、课程和地点等公共条目可匿名保留。备用账号不会注销。")
                CommunityPassword(title: "当前密码", value: $password)
                if let failure { Text(failure).foregroundStyle(.red) }
                Button("注销当前社区账号",role:.destructive) { confirm = true }
                    .disabled(password.isEmpty || session.storageAccount != account || !session.signedIn)
            }
        }.navigationTitle("注销账号").disabled(busy)
        .onChange(of:session.storageAccount) { _, next in if next != account { password = ""; dismiss() } }
        .confirmationDialog("永久注销 \(session.user.text("nickname"))？该操作无法撤销。",
                            isPresented:$confirm,titleVisibility:.visible) {
            Button("确认注销",role:.destructive) {
                guard !busy else { return }
                busy = true
                Task {
                    defer { password = ""; busy = false }
                    do { try await session.deleteAccount(account:account,password:password); dismiss() }
                    catch { failure = error.toolboxMessage }
                }
            }
        }
    }
}

struct CommunityPassword: View {
    let title: String
    @Binding var value: String
    var newPassword = false
    var submit: (() -> Void)? = nil
    @State private var visible = false
    @Environment(\.scenePhase) private var scene
    var body: some View {
        HStack {
            Group {
                if visible { TextField(title, text: $value) }
                else { SecureField(title, text: $value) }
            }
            .textContentType(newPassword ? .newPassword : .password)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(submit == nil ? .done : .go).onSubmit { submit?() }
            Button(visible ? "隐藏密码" : "显示密码", systemImage: visible ? "eye.slash" : "eye") {
                visible.toggle()
            }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }.privacySensitive()
        .onChange(of: scene) { _, state in if state != .active { visible = false } }
    }
}

struct CampusEmailPage: View {
    enum Mode: String {
        case login = "验证码登录", second = "登录并切换", register = "注册社区账号"
        case bind = "绑定校园邮箱", reset = "重设社区密码"
        var newPassword: Bool { self == .register || self == .reset }
    }
    let mode: Mode
    var completed: (() -> Void)? = nil
    @EnvironmentObject private var session: CommunitySession
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var code = ""
    @State private var password = ""
    @State private var nickname = ""
    @State private var hint = ""
    @State private var taken = false
    @State private var agreed = false
    @State private var sending = false
    @State private var saving = false
    @State private var retryAt = Date.distantPast
    @State private var message = ""
    @State private var resetDone = false
    private var email: String? { CommunityHost.schoolEmail(address) }
    private var name: String { nickname.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSubmit: Bool {
        email != nil && code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
        && (!mode.newPassword || password.count >= 8)
        && (mode != .register || ((2...16).contains(name.count) && !taken))
        && (mode == .bind || mode == .reset || agreed)
    }

    var body: some View {
        Form {
            if mode == .register {
                Section("社区昵称 · 输入后会向社区查询可用性") {
                    TextField("2–16 个字符", text: $nickname).autocorrectionDisabled()
                    if !hint.isEmpty { Text(hint).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            Section {
                TextField("10 位学号或校园邮箱", text: $address)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: address) { code = ""; message = "" }
                HStack {
                    TextField("6 位验证码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode).onSubmit { submitIfReady() }
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        let remaining = Int(ceil(retryAt.timeIntervalSince(tick.date)))
                        Button(remaining > 0 ? "\(remaining) 秒后重发" : "发送验证码") {
                            guard let email, Date() >= retryAt, !sending else { return }
                            sending = true
                            Task { await sendCode(email) }
                        }.buttonStyle(.borderless).disabled(email == nil || remaining > 0)
                    }.fixedSize()
                }
                if mode.newPassword {
                    CommunityPassword(title: "社区密码（至少 8 位）", value: $password, newPassword: true, submit: submitIfReady)
                }
            } footer: {
                Text("输入学号会自动补全校园邮箱域名 stu.hit.edu.cn。请勿在工具箱输入学校邮箱的密码。")
            }
            if mode != .reset && mode != .bind { Section { CommunityConsent(agreed: $agreed) } }
            if !message.isEmpty { Text(message).font(.callout) }
            Button(action: submitIfReady) {
                HStack {
                    Text(mode.rawValue)
                    if saving || sending { ProgressView() }
                }
            }.disabled(!canSubmit)
            DisclosureGroup("如何激活邮箱和收取验证码？") {
                Text("在「哈工大」App 的「应用」中打开「更多」，在「日常办公」找到「邮箱助手」。")
                Text("首次使用请点「激活邮箱」，核对学号和邮箱地址，按学校提示完成激活。")
                Text("登录学校网页邮箱，打开最新一封验证码邮件。若未收到，请检查垃圾邮件和学号。")
                Text("使用邮件客户端收信时，可在学校网页邮箱中生成客户端专用密码。").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(mode.rawValue).navigationBarTitleDisplayMode(.inline)
        .disabled(saving || sending)
        .navigationBarBackButtonHidden(saving)
        .interactiveDismissDisabled(saving)
        .alert("密码已重设，请使用新密码登录", isPresented: $resetDone) { Button("完成") { dismiss() } }
        .task(id: name) {
            hint = ""; taken = false
            guard mode == .register, (2...16).contains(name.count) else { return }
            let checking = name
            do {
                try await Task.sleep(for: .milliseconds(600))
                let row = try await session.request("/api/auth/check-nickname", "POST", ["nickname": checking])
                guard !Task.isCancelled, checking == name, row["available"] != nil else { return }
                taken = !row.flag("available")
                hint = taken ? "此昵称不可用，请换一个" : "昵称可用"
            } catch {
                if !Task.isCancelled && checking == name { hint = "暂时无法预查，注册时会再次检查。" }
            }
        }
    }

    private func submitIfReady() {
        guard let email, canSubmit, !saving, !sending else { return }
        saving = true
        Task { await submit(email) }
    }

    private func sendCode(_ email: String) async {
        defer { sending = false }
        var body: RainJSON = ["email": email]
        if mode == .login || mode == .second { body["purpose"] = "login" }
        if mode == .reset { body["purpose"] = "reset" }
        do {
            let reply = try await session.request("/api/auth/send-code", "POST", body)
            retryAt = Date().addingTimeInterval(Double(reply.text("retry_after")) ?? 30)
            message = "验证码已发送。若未收到，请核对学号并检查垃圾邮件和广告邮件。"
        } catch { message = error.toolboxMessage }
    }

    private func submit(_ email: String) async {
        defer { saving = false }
        message = ""
        do {
            var fields: RainJSON = ["email": email, "code": code]
            if mode.newPassword { fields["password"] = password }
            switch mode {
            case .second:
                try await session.addAccount(nickname: email, password: "", code: code)
            case .bind:
                guard session.signedIn else { throw AssessmentFailure.message("请先登录。") }
                _ = try await session.request("/api/auth/bind-email", "POST", fields)
                try? await session.refresh()
            case .reset:
                _ = try await session.request("/api/auth/reset-password", "POST", fields)
                password = ""; code = ""; resetDone = true
                return
            case .login, .register:
                if mode == .register { fields["nickname"] = name }
                let result = try await session.request(mode == .login ? "/api/auth/login-code" : "/api/auth/register", "POST", fields)
                guard !result.text("token").isEmpty else { throw RainError.response }
                try session.install(result.text("token"), user: result.object("user"))
            }
            password = ""; code = ""
            if let completed { completed() } else { dismiss() }
        } catch { message = error.toolboxMessage }
    }
}

struct MyFeedback: View {
    @EnvironmentObject private var session: CommunitySession
    @State private var records: [RainJSON] = []
    @State private var status = "正在加载…"
    private func progress(_ value: String) -> String {
        ["accepted": "已采纳", "doing": "处理中", "done": "已完成"][value] ?? "待处理"
    }
    var body: some View {
        List {
            if records.isEmpty { Text(status).foregroundStyle(.secondary) }
            ForEach(records.indices, id: \.self) { index in
                let row = records[index]
                Section {
                    Text(row.text("body"))
                    ForEach(row.rows("progress_history").indices, id: \.self) { i in
                        let entry = row.rows("progress_history")[i]
                        Text(progress(entry.text("progress")) + "  " + entry.text("note")).font(.subheadline)
                    }
                    ForEach(row.rows("replies").indices, id: \.self) { i in
                        let reply = row.rows("replies")[i]
                        Text((reply.flag("from_admin") ? "管理员回复  " : "我  ") + reply.text("body"))
                        ReplyImages(row: reply)
                    }
                } header: {
                    HStack {
                        Text(progress(row.text("progress")))
                        Spacer()
                        if let date = row.timestamp("created_at") { Text(date, style: .date) }
                    }
                }
            }
        }
        .navigationTitle("反馈进度")
        .task { await load() }.refreshable { await load() }
    }

    private func load() async {
        do {
            records = try await session.request("/api/me/feedback").rows("feedback")
            status = "暂时没有反馈"
        } catch { status = error.toolboxMessage }
    }
}

enum IOSRelease {
    static func newer(_ row: RainJSON, than installed: String) -> String? {
        guard row["draft"] as? Bool == false, row["prerelease"] as? Bool == false,
              row.rows("assets").contains(where: { $0.text("name").hasSuffix(".ipa") }) else { return nil }
        let tag = row.text("tag_name")
        guard tag.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options:.regularExpression) != nil else { return nil }
        let version = String(tag.dropFirst())
        return version.compare(installed,options:.numeric) == .orderedDescending ? tag : nil
    }

    static func check() async -> String? {
        let defaults = UserDefaults.standard
        let key = "ios.release.checked"
        guard Date().timeIntervalSince1970 - defaults.double(forKey:key) > 86400,
              let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              let url = URL(string:"https://api.github.com/repos/yiqun07/hawei-toolbox-ios/releases/latest") else { return nil }
        guard let (data,response) = try? await URLSession.shared.data(for:URLRequest(url:url,timeoutInterval:8)),
              response.url?.host == url.host, response.url?.scheme == "https",
              let http = response as? HTTPURLResponse, [200,404].contains(http.statusCode), !Task.isCancelled else { return nil }
        defaults.set(Date().timeIntervalSince1970,forKey:key)
        guard http.statusCode == 200, data.count < 1_000_000,
              let row = try? JSONSerialization.jsonObject(with:data) as? RainJSON else { return nil }
        return newer(row,than:installed)
    }
}
