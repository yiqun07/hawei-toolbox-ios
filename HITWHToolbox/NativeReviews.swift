import Security
import SwiftUI
import PhotosUI
import ImageIO

@MainActor
final class CommunitySession: ObservableObject {
    @Published private(set) var user: RainJSON = [:]
    @Published var badges: [String: Int] = [:]
    @Published var openVotes = 0
    private var token = ""
    private(set) var generation = UUID()

    // Persist just enough to identify a saved login. Roles always come from the server.
    private struct Login: Codable {
        let id: String
        let nickname: String
        let seq: String
        let token: String

        init(_ token: String, _ user: RainJSON) throws {
            let id = user.text("id")
            guard !token.isEmpty, (Int64(id) ?? 0) > 0 else { throw RainError.response }
            self.id = id
            self.token = token
            nickname = user.text("nickname")
            seq = user.text("seq")
        }
        var profile: RainJSON { ["id": id, "nickname": nickname, "seq": seq] }
    }

    private struct Logins: Codable {
        let active: Login?
        let other: Login?
    }
    private enum LoginError: Error { case expired }
    @Published private var other: Login?
    var otherProfile: RainJSON? { other?.profile }
    private var storageUnavailable = false
    // Only block overlapping rating requests, never persist a delay after a reply.
    private var pendingRatings = Set<String>()
    private let network = URLSession(configuration: .ephemeral, delegate: SameOriginRedirect(), delegateQueue: nil)
    private func key(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.hitwh.toolbox.community", kSecAttrAccount as String: name]
    }

    private func readItem(_ name: String) throws -> Data? {
        var lookup = key(name)
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw RainError.response }
        return data
    }

    private func writeItem(_ data: Data?) throws {
        let target = key("session.v2")
        if let data {
            let attrs: [String: Any] = [kSecValueData as String: data,
                                       kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
            var status = SecItemUpdate(target as CFDictionary, attrs as CFDictionary)
            if status == errSecItemNotFound { status = SecItemAdd(target.merging(attrs) { _, new in new } as CFDictionary, nil) }
            guard status == errSecSuccess else { throw AssessmentFailure.message("钥匙串未能保存登录信息。") }
        } else {
            let status = SecItemDelete(target as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AssessmentFailure.message("无法清除登录信息。") }
        }
    }

    private func removeLegacy() throws {
        let status = SecItemDelete(key("session") as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AssessmentFailure.message("无法清理旧版登录信息。") }
        UserDefaults.standard.removeObject(forKey: "community.userID")
    }

    init() {
        do {
            if let data = try readItem("session.v2") {
                let saved = try JSONDecoder().decode(Logins.self, from: data)
                token = saved.active?.token ?? ""
                user = saved.active?.profile ?? [:]
                other = saved.other
            } else if let legacy = try readItem("session") {
                token = String(decoding: legacy, as: UTF8.self)
            }
        } catch { storageUnavailable = true }
        restoreBadges()
    }

    private func persist(_ active: Login?, other: Login?) throws {
        guard !storageUnavailable else { throw AssessmentFailure.message("无法读取登录信息，请解锁设备后重启应用。") }
        if active == nil && other == nil {
            // Never resurrect a pre-migration session after signing out.
            try removeLegacy()
            try writeItem(nil)
        } else {
            try writeItem(JSONEncoder().encode(Logins(active: active, other: other)))
            try? removeLegacy()
        }
    }

    var storageAccount: String { user.text("id").isEmpty ? (signedIn ? UserDefaults.standard.string(forKey: "community.userID") ?? "pending" : "guest") : user.text("id") }
    var signedIn: Bool { !token.isEmpty }
    var communityNumber: String? {
        Self.number(for: user)
    }
    static func number(for row: RainJSON) -> String? {
        let seq = row.text("seq").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !seq.isEmpty, seq.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return "#" + String(repeating: "0", count: max(0, 5 - seq.count)) + seq
    }
    var admin: Bool { signedIn && ["1", "true"].contains(user.text("is_admin").lowercased()) }
    var operatorOnly: Bool { signedIn && !admin && ["1", "true"].contains(user.text("is_ops").lowercased()) }
    var canManage: Bool { admin || operatorOnly }

    func request(_ path: String, _ method: String = "GET", _ body: RainJSON? = nil,
                 upload: (type: String, bytes: Data)? = nil, checkingOther: Bool = false) async throws -> RainJSON {
        try Task.checkCancellation()
        // The public groups page permits staff to manage visible entries. Listing
        // hidden groups and changing their order or status are separate admin actions.
        let groupFields: Set<String> = ["id", "name", "group_no", "description", "qr_clear", "qr_data"]
        let publicGroupEdit = method == "POST" && body.map { fields in
            (path == "/api/admin/friend-groups/save" && Set(fields.keys).isSubset(of: groupFields))
            || (path == "/api/admin/friend-groups/action" && fields.text("action") == "delete"
                && Set(fields.keys) == ["id", "action"])
        } == true
        if path.hasPrefix("/api/admin/friend-groups/") && !(admin || (operatorOnly && publicGroupEdit)) {
            throw AssessmentFailure.message("当前账号没有此项友群管理权限。")
        }
        if !signedIn && ((path.hasPrefix("/api/majors/") && method != "GET")
                         || (path.hasPrefix("/api/club/") && method != "GET")
                         || path.hasPrefix("/api/stickers/")) {
            throw AssessmentFailure.message("请先登录社区账号。")
        }
        if path.hasPrefix("/api/admin/life/") && !canManage { throw AssessmentFailure.message("当前账号没有生活点评管理权限。") }
        if path.hasPrefix("/api/admin/titles") || path.hasPrefix("/api/admin/tickets") {
            throw AssessmentFailure.message("称号与兑换券管理仅在网页后台开放。")
        }
        if (path.hasPrefix("/api/titles") || path == "/api/me/title") && !signedIn {
            throw AssessmentFailure.message("请先登录社区账号。")
        }
        if path == "/api/staff/announcement" && !admin { throw AssessmentFailure.message("仅完整管理员可发布公告。") }
        if path.hasPrefix("/api/staff/") && !canManage { throw AssessmentFailure.message("当前账号没有管理权限。") }
        if path == "/api/me/delete" && (!signedIn || method != "POST" || body?.text("password").isEmpty != false) {
            throw AssessmentFailure.message("请输入当前账号的密码。")
        }
        if path.hasPrefix("/api/users/") && path.hasSuffix("/messages") && !admin {
            throw AssessmentFailure.message("仅完整管理员可以发起私信。")
        }
        if operatorOnly {
            let route = String(path.prefix { $0 != "?" })
            let restrictedPosts = ["/api/teachers", "/api/courses", "/api/replies", "/api/course-replies"]
            let blocked = (method == "POST" && restrictedPosts.contains(route))
                || (route.hasPrefix("/api/admin/") && !route.hasPrefix("/api/admin/life/") && !publicGroupEdit)
                || route.hasPrefix("/api/users") || route.hasSuffix("/tickets")
                || (route.hasPrefix("/api/reports") && !(route == "/api/reports" && method == "POST"))
                || route == "/api/courses/import" || route == "/api/teachers/merge"
                || (method == "DELETE" && route.range(of: #"^/api/(teachers|courses)/[0-9]+$"#, options: .regularExpression) != nil)
            if blocked { throw AssessmentFailure.message("该操作仅限完整管理员。") }
        }
        guard let url = CommunityHost.api(path) else { throw RainError.response }
        let ratingWrite = method == "POST" && ["/api/reviews", "/api/course-reviews", "/api/majors/reviews"].contains(path)
        let ratingKey = ratingWrite ? storageAccount + path : nil
        if let ratingKey, !pendingRatings.insert(ratingKey).inserted {
            throw AssessmentFailure.message("上一条评分正在提交，请稍候。")
        }
        defer { if let ratingKey { pendingRatings.remove(ratingKey) } }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("ios", forHTTPHeaderField: "X-Client")
        let startingGeneration = generation
        let credential: String
        if checkingOther {
            guard path == "/api/me", method == "GET", body == nil, upload == nil, let other else { throw RainError.response }
            credential = other.token
        } else {
            let publicAuth = ["/api/auth/login", "/api/auth/register", "/api/auth/login-code",
                              "/api/auth/reset-password", "/api/auth/check-nickname", "/api/auth/send-code"]
            let binding = path == "/api/auth/send-code" && signedIn && body?["purpose"] == nil
            credential = publicAuth.contains(path) && !binding ? "" : token
        }
        if !credential.isEmpty { req.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization") }
        if let upload {
            guard ["/api/life/images","/api/club/upload"].contains(path), method == "POST", signedIn else { throw RainError.response }
            if path == "/api/club/upload" { req.timeoutInterval = 180 }
            req.setValue(upload.type, forHTTPHeaderField: "Content-Type")
            req.httpBody = upload.bytes
        } else if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await network.data(for: req)
        try Task.checkCancellation()
        guard generation == startingGeneration else { throw CancellationError() }
        let json = (try? JSONSerialization.jsonObject(with: data) as? RainJSON) ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (ratingWrite || path == "/api/life/reviews"), status == 429 {
            let message = json.text("message")
            let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
            if let seconds = header.flatMap(Int.init) ?? Int(json.text("retry_after")), seconds > 0 {
                let reason = message.isEmpty ? "评分暂未提交。" : message
                throw AssessmentFailure.message(reason + "\n请在 \(seconds) 秒后重试。")
            }
            throw AssessmentFailure.message(message.isEmpty ? "评分请求过于频繁，请稍后重试。" : message)
        }
        if status == 401, checkingOther { throw LoginError.expired }
        if status == 401, !credential.isEmpty, path != "/api/me/delete", !path.hasPrefix("/api/admin/") { try install("", user: [:]) }
        guard (200..<300).contains(status), json["ok"] as? Bool == true else {
            throw AssessmentFailure.message(json.text("message").isEmpty ? "请求未完成（\(status)），请重试。" : json.text("message"))
        }
        return json
    }

    func deleteAccount(account: String, password: String) async throws {
        guard signedIn, account == storageAccount, let id = Int64(account), id > 0, !password.isEmpty else {
            throw AssessmentFailure.message("请确认当前账号和密码。")
        }
        _ = try await request("/api/me/delete", "POST", ["password":password])
        try install("",user:[:])
        UserDefaults.standard.removeObject(forKey:"community.badges." + account)
        for kind in ["reviews","messages"] {
            let file = URL.applicationSupportDirectory.appending(path:"CommunityCache",directoryHint:.isDirectory)
                .appending(path:account + "-" + kind + ".json")
            try? FileManager.default.removeItem(at:file)
        }
    }

    enum PhotoSource: String {
        case feedback = "feedback/image"
        case reply = "feedback/reply/image"
        case idea = "idea/image"
    }
    func feedbackImage(key: String, source: PhotoSource = .feedback) async throws -> Data {
        guard signedIn, source != .feedback || canManage, !key.isEmpty, !key.contains(".."),
              let encoded = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = CommunityHost.api("/api/" + source.rawValue + "/" + encoded) else { throw RainError.response }
        let startingGeneration = generation
        let credential = token
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("ios", forHTTPHeaderField: "X-Client")
        request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        let (data, response) = try await network.data(for: request)
        guard generation == startingGeneration, signedIn, source != .feedback || canManage, (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true, data.count < 8_000_000 else { throw RainError.response }
        return data
    }

    func install(_ value: String, user: RainJSON) throws {
        let next = value.isEmpty ? nil : try Login(value, user)
        if signedIn, let next, !self.user.text("id").isEmpty, self.user.text("id") != next.id {
            throw AssessmentFailure.message("账号已变更，请重试。")
        }
        try activate(next, profile: user, keeping: next?.id == other?.id ? nil : other)
    }

    private func activate(_ active: Login?, profile: RainJSON, keeping backup: Login?) throws {
        try persist(active, other: backup)
        generation = UUID()
        token = active?.token ?? ""
        user = active == nil ? [:] : profile
        other = backup
        restoreBadges()
    }

    func addAccount(nickname: String, password: String, code: String? = nil) async throws {
        guard signedIn, other == nil else { throw AssessmentFailure.message("最多保存两个账号，请先移除备用账号。") }
        let current = try Login(token, user)
        let name = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let duplicate = AssessmentFailure.message("这是当前账号，请用另一个社区账号登录。")
        guard !name.isEmpty, code != nil || !password.isEmpty else { throw AssessmentFailure.message("请输入昵称和密码。") }
        guard name != current.nickname else { throw duplicate }
        let start = generation
        let reply: RainJSON
        if let code {
            guard let email = CommunityHost.schoolEmail(name), code.utf8.count == 6,
                  code.utf8.allSatisfy({ (48...57).contains($0) }) else { throw RainError.response }
            reply = try await request("/api/auth/login-code", "POST", ["email": email, "code": code])
        } else {
            reply = try await request("/api/auth/login", "POST", ["nickname": CommunityHost.loginName(name), "password": password])
        }
        guard generation == start else { throw CancellationError() }
        let profile = reply.object("user")
        let next = try Login(reply.text("token"), profile)
        guard next.id != current.id, next.token != token else { throw duplicate }
        try activate(next, profile: profile, keeping: current)
    }

    func switchAccount() async throws {
        guard let target = other else { throw RainError.response }
        let start = generation
        do {
            let profile = try await request("/api/me", checkingOther: true).object("user")
            guard generation == start else { throw CancellationError() }
            guard profile.text("id") == target.id else { throw AssessmentFailure.message("账号身份不匹配，请移除后重新添加。") }
            let backup = signedIn ? try Login(token, user) : nil
            try activate(Login(target.token, profile), profile: profile, keeping: backup)
        } catch LoginError.expired {
            guard generation == start else { throw CancellationError() }
            try forgetOther()
            throw AssessmentFailure.message("备用账号登录已过期，请重新登录该账号。")
        }
    }

    func forgetOther() throws {
        guard other != nil else { return }
        try persist(signedIn ? Login(token, user) : nil, other: nil)
        generation = UUID()
        other = nil
    }

    func refresh() async throws {
        guard signedIn else { return }
        let start = generation
        let profile = try await request("/api/me").object("user")
        guard generation == start else { throw CancellationError() }
        guard (Int64(profile.text("id")) ?? 0) > 0 else { throw RainError.response }
        if user.text("id").isEmpty {
            try install(token, user: profile)
        } else {
            guard profile.text("id") == user.text("id") else { throw RainError.response }
            user = profile
        }
    }
}

struct NativeCommunity: View {
    var inSettings = false
    @EnvironmentObject private var session: CommunitySession

    var body: some View {
        CommunityAccountForm(inSettings: inSettings).id(session.storageAccount)
    }
}

private struct CommunityAccountForm: View {
    let inSettings: Bool
    @EnvironmentObject private var features: FeatureSettings
    @EnvironmentObject private var session: CommunitySession
    @State private var agreed = false
    @State private var nickname = ""
    @State private var password = ""
    @State private var newPassword = ""
    @State private var error: String?
    @State private var busy = false
    @State private var admin = false
    @State private var editor: CommunityAction?
    @State private var avatarPhoto: PhotosPickerItem?
    @State private var contribution = ""
    @State private var addingAccount = false
    @State private var removingAccount = false

    var body: some View {
        Form {
            if !session.signedIn, session.otherProfile != nil { accountSwitcher }
            if session.signedIn {
                Section("社区账号") {
                    HStack(spacing: 12) {
                        CommunityAvatar(row: session.user, size: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 5) {
                                Text(session.user.text("nickname")).font(.headline).lineLimit(1)
                                if let number = session.communityNumber {
                                    Text(number).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                TitleChip(row: CommunityTitle.chip(session.user))
                            }
                            if session.canManage { Text(session.admin ? "管理员" : "运营管理员").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                accountSwitcher
                Section {
                    NavigationLink {
                        CommunityTitles()
                    } label: {
                        Label("我的称号", systemImage: "medal.fill")
                    }
                    NavigationLink { CommunityContribution() } label: {
                        LabeledContent("社区贡献值", value: contribution.isEmpty ? "查看排行榜" : contribution)
                    }
                    NavigationLink("消息") { CommunityInbox().id(session.storageAccount) }.badge(session.unread)
                    NavigationLink("我的评价") { CommunityPersonalList().id(session.storageAccount) }
                }
                Section("个人资料") {
                    if session.user.flag("email_bound") || !session.user.text("email").isEmpty {
                        LabeledContent("校园邮箱", value: session.user.text("email").isEmpty ? "已绑定" : session.user.text("email"))
                    } else if session.user.flag("club_admin") || !session.user.object("club_admin").isEmpty {
                        LabeledContent("校园邮箱", value: "社团管理员无需绑定")
                    } else {
                        NavigationLink("绑定校园邮箱") { CampusEmailPage(mode: .bind).id(session.storageAccount) }
                        if let deadline = session.user.timestamp("email_bind_deadline") {
                            Text("请在 \(deadline.formatted(date: .abbreviated, time: .omitted)) 前完成绑定，以免影响社区互动。").font(.footnote)
                        }
                    }
                    PhotosPicker("更换头像", selection: $avatarPhoto, matching: .images)
                    Button("修改昵称") { editor = .profile }
                    DisclosureGroup("修改密码") {
                        CommunityPassword(title: "原密码", value: $password)
                        CommunityPassword(title: "新密码（至少 8 位）", value: $newPassword, newPassword: true)
                        Button("保存新密码") {
                            run {
                                let reply = try await session.request("/api/me/password", "POST", ["old": password, "new": newPassword])
                                guard !reply.text("token").isEmpty else { throw RainError.response }
                                try session.install(reply.text("token"), user: session.user)
                                password = ""
                                newPassword = ""
                            }
                        }.disabled(password.isEmpty || newPassword.count < 8)
                    }
                }
                Section {
                    Button("意见反馈") { editor = .feedback }
                    NavigationLink("反馈进度") { MyFeedback().id(session.storageAccount) }
                    if !features.disabled.contains(.wish) { Button("许愿盒") { editor = .suggestion } }
                    if session.canManage { Button("社区管理后台") { admin = true }.badge(session.pendingFeedback + session.pendingReports) }
                }
                if session.admin { NavigationLink("发公告") { BulletinEditor().id(session.storageAccount) } }
                NavigationLink("注销账号") { DeleteCommunityAccount(account:session.storageAccount) }
                Button("退出当前账号", role: .destructive) {
                    run {
                        _ = try await session.request("/api/auth/logout", "POST")
                        try session.install("", user: [:])
                        password = ""
                        newPassword = ""
                    }
                }
            } else {
                Section("社区账号") {
                    TextField("昵称、10 位学号或校园邮箱", text: $nickname).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    CommunityPassword(title: "密码", value: $password, submit: login)
                    CommunityConsent(agreed:$agreed)
                    Button("登录", action: login).disabled(!agreed || nickname.isEmpty || password.isEmpty)
                    NavigationLink("校园邮箱验证码登录") { CampusEmailPage(mode: .login) }
                    NavigationLink("注册社区账号") { CampusEmailPage(mode: .register) }
                    NavigationLink("忘记密码") { CampusEmailPage(mode: .reset) }
                }
            }
            if busy { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            if inSettings { ToolboxSettingsSections() }
        }
        .disabled(busy)
        .navigationTitle(inSettings ? "设置" : "社区账号")
        .sheet(isPresented: $addingAccount) { AddCommunityAccount() }
        .confirmationDialog("从本机移除备用账号？", isPresented: $removingAccount, titleVisibility: .visible) {
            Button("移除备用账号", role: .destructive) { run { try session.forgetOther() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("移除后需重新输入密码。不会注销社区账号，也不会删除评价。")
        }
        .task { do { try await session.refresh(); await session.updateBadges() } catch { self.error = error.toolboxMessage } }
        .task(id: session.storageAccount) {
            password = ""; newPassword = ""; agreed = false
            contribution = ""
            guard session.signedIn else { return }
            if let result = try? await session.request("/api/contribution"), !Task.isCancelled {
                let total = result.object("contribution")
                let rank = total.countValue("rank")
                contribution = total.text("score") + " 分" + (rank > 0 ? " · 第 \(rank) 名" : "")
            }
        }
        .onChange(of: avatarPhoto) { _, photo in
            guard let photo else { return }
            run {
                defer { avatarPhoto = nil }
                guard let original = try await photo.loadTransferable(type: Data.self),
                      let source = CGImageSourceCreateWithData(original as CFData, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 256
                      ] as CFDictionary),
                      let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.82) else {
                    throw AssessmentFailure.message("无法读取图片，请换一张再试。")
                }
                _ = try await session.request("/api/me/avatar", "POST", ["data": jpeg.base64EncodedString(), "mime": "image/jpeg"])
                try await session.refresh()
            }
        }
        .sheet(isPresented: $admin) {
            CommunityAdmin { path, method, body in try await session.request(path, method, body) }
        }
        .onChange(of: features.disabled) { _, disabled in
            if disabled.contains(.wish), editor == .suggestion { editor = nil }
        }
        .sheet(item: $editor) { action in
            NavigationStack { CommunityEditor(action: action) }
        }
    }
    private var accountSwitcher: some View {
        Section {
            if let row = session.otherProfile {
                HStack(spacing: 10) {
                    Button {
                        run { try await session.switchAccount() }
                    } label: {
                        HStack(spacing: 10) {
                            CommunityAvatar(row: row, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.text("nickname")).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                if let number = CommunitySession.number(for: row) {
                                    Text(number).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Label(session.signedIn ? "切换" : "登录", systemImage: "arrow.left.arrow.right")
                                .font(.subheadline.weight(.semibold)).fixedSize()
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.borderless)
                    Menu {
                        Button("从本机移除", systemImage: "trash", role: .destructive) { removingAccount = true }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                    }.buttonStyle(.borderless).accessibilityLabel("管理备用账号")
                }
            } else {
                Button { addingAccount = true } label: {
                    Label("添加第二个账号", systemImage: "person.badge.plus")
                }.disabled(session.user.text("id").isEmpty)
            }
        } header: {
            if session.otherProfile != nil { Text("快捷切换") }
        }
    }

    private func login() {
        let name = CommunityHost.loginName(nickname)
        guard agreed, !name.isEmpty, !password.isEmpty, !busy else { return }
        run {
            let reply = try await session.request("/api/auth/login", "POST", ["nickname": name, "password": password])
            guard !reply.text("token").isEmpty else { throw RainError.response }
            try session.install(reply.text("token"), user: reply.object("user"))
            password = ""
        }
    }

    private func run(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        let generation = session.generation
        busy = true
        error = nil
        Task {
            defer { busy = false }
            guard session.generation == generation else { return }
            do { try await operation() } catch is CancellationError { } catch { self.error = error.toolboxMessage }
        }
    }
}

private struct AddCommunityAccount: View {
    @State private var agreed = false
    @EnvironmentObject private var session: CommunitySession
    @Environment(\.dismiss) private var dismiss
    @State private var nickname = ""
    @State private var password = ""
    @State private var busy = false
    @State private var failure: String?

    private func login() {
        guard !busy, agreed, !CommunityHost.loginName(nickname).isEmpty, !password.isEmpty else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await session.addAccount(nickname: nickname, password: password)
                password = ""
                dismiss()
            } catch is CancellationError { dismiss() }
            catch { failure = error.toolboxMessage }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("昵称、10 位学号或校园邮箱", text: $nickname).textContentType(.username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    CommunityPassword(title: "密码", value: $password, submit: login)
                    CommunityConsent(agreed:$agreed)
                } footer: {
                    Text("登录后将切换到新账号。两个账号的登录凭证只保存在本机钥匙串中，应用不保存密码。")
                }
                NavigationLink("校园邮箱验证码登录") { CampusEmailPage(mode: .second, completed: { dismiss() }) }
                if let failure { Text(failure).foregroundStyle(.red) }
                Button(action: login) {
                    HStack {
                        Spacer()
                        if busy { ProgressView() } else { Text("登录并切换").fontWeight(.semibold) }
                        Spacer()
                    }
                }.disabled(!agreed || nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
            .disabled(busy)
            .navigationTitle("添加第二个账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
        }
        .interactiveDismissDisabled(busy)
    }
}

struct CommunityAvatar: View {
    let row: RainJSON
    let size: CGFloat

    private var url: URL? {
        let idText = row.text("user_id").isEmpty ? row.text("id") : row.text("user_id")
        guard let id = Int64(idText), id > 0, let version = Int64(row.text("avatar_ver")), version > 0 else { return nil }
        return CommunityHost.api("/api/avatar/\(id)?v=\(version)")
    }
    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image { image.resizable().scaledToFill() }
            else {
                ZStack {
                    Circle().fill(.tint.opacity(0.15))
                    Text(row.text("nickname").first.map(String.init) ?? "?").font(.system(size: size * 0.43, weight: .semibold))
                }
            }
        }.frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
    }
}

private struct CommunityContribution: View {
    @EnvironmentObject private var session: CommunitySession
    @State private var monthly = false
    @State private var details: RainJSON = [:]
    @State private var ranking: [RainJSON] = []
    @State private var detailError: String?
    @State private var rankingError: String?
    @State private var loading = true

    var body: some View {
        List {
            if loading { ProgressView() }
            Picker("榜单", selection: $monthly) {
                Text("总榜").tag(false)
                Text("月榜").tag(true)
            }.pickerStyle(.segmented)
            Text(monthly ? "每月 16 日结算上周期前十并清零。本周期每日登录加 1 分，最多 15 分，每投一票加 1 分，新增评价与添加包含生活点评和生活地点，另计奖励分。" : "加入每天 1 分，有效评价和生活点评每条 1.5 分，添加老师、课程或生活地点每项 1 分，每投一票加 1 分，另计奖励分。")
                .font(.footnote).foregroundStyle(.secondary)
            Section(monthly ? "我的本周期贡献" : "我的贡献值") {
                if let detailError { Text(detailError).foregroundStyle(.secondary); Button("重试") { Task { await load() } } }
                if !details.isEmpty {
                    LabeledContent("总分", value: details.text("score"))
                    if details["rank"] != nil {
                        let rank = details.countValue("rank")
                        LabeledContent("个人排名", value: rank > 0 ? "第 \(rank) 名" : "暂未上榜")
                    }
                    if details["votes"] != nil { LabeledContent("参与投票", value: details.text("votes") + " 票") }
                    LabeledContent(monthly ? "登录天数" : "加入天数", value: details.text(monthly ? "login_days" : "days"))
                    LabeledContent("已通过的评价", value: details.text("reviews"))
                    LabeledContent("已通过的老师与课程", value: details.text("adds"))
                    LabeledContent("额外奖励", value: details.text("bonus"))
                }
            }
            Section("排行榜 · 前十") {
                if let rankingError { Text(rankingError).foregroundStyle(.secondary); Button("重试") { Task { await load() } } }
                ForEach(Array(ranking.prefix(10).enumerated()), id: \.offset) { index, row in
                    HStack {
                        Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                        CommunityAvatar(row: row, size: 26)
                        VStack(alignment: .leading) {
                            HStack(spacing: 5) {
                                TitleChip(row: CommunityTitle.chip(row))
                                Text(row.text("nickname"))
                            }
                            if row["votes"] != nil { Text("参与投票 " + row.text("votes") + " 次").font(.caption).foregroundStyle(.secondary) }
                            Text((monthly ? "登录 " + row.text("login_days") : "加入 " + row.text("days")) + " 天 · 评价 " + row.text("reviews") + " · 添加 " + row.text("adds")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(row.text("score")).bold()
                    }
                }
                if !loading, ranking.isEmpty, rankingError == nil { Text("暂无排行").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("贡献值")
        .task(id: monthly) { details = [:]; ranking = []; await load() }
        .refreshable { await load() }
    }

    private func load() async {
        loading = true
        let month = monthly
        defer { if monthly == month { loading = false } }
        do {
            let result = try await session.request("/api/contribution")
            guard monthly == month, !Task.isCancelled else { return }
            details = result.object(month ? "month" : "contribution")
            detailError = nil
        } catch { if !Task.isCancelled { detailError = error.toolboxMessage } }
        guard !Task.isCancelled, session.signedIn else { return }
        do {
            let result = try await session.request("/api/contribution/rank?board=" + (month ? "month" : "total"))
            guard monthly == month, !Task.isCancelled else { return }
            ranking = result.rows("list")
            rankingError = nil
        } catch { if !Task.isCancelled { rankingError = error.toolboxMessage } }
    }
}

struct ReviewKind {
    let teacher: Bool
    var name: String { teacher ? "老师" : "课程" }
    var list: String { teacher ? "teachers" : "courses" }
    var single: String { teacher ? "teacher" : "course" }
    var reviews: String { teacher ? "/api/reviews" : "/api/course-reviews" }
    var replies: String { teacher ? "/api/replies" : "/api/course-replies" }
    var path: String { "/api/" + list }
    var axes: [String] { teacher ? ["teach","duty","grade"] : ["quality","exam","grade"] }
    var labels: [String] { teacher ? ["讲课质量","认真负责","给分厚道"] : ["课程质量","考核合理度","给分厚道"] }
    func values(_ row: RainJSON) -> [Int] {
        let fallback = Self.rounded(row)
        return axes.map { key in
            guard let n = Int(row.object("dims").text(key)), (1...5).contains(n) else { return fallback }
            return n
        }
    }
    static func rounded(_ row: RainJSON) -> Int {
        guard let v = Double(row.text("rating")), (1...5).contains(v) else { return 0 }
        return Int(v.rounded())
    }
    static func sticker(_ row: RainJSON) -> Int? {
        let item = row.object("sticker")
        guard item.isEmpty || item.text("status") == "approved" else { return nil }
        return Int(item.text("id")) ?? Int(row.text("sticker_id"))
    }
}

extension CommunitySession {
    // POST updates only the signed-in user's review. Moderation uses separate DELETE routes.
    func saveOwnReview(kind: ReviewKind, target: Int64, stars: Int, text: String,
                       scores: [Int]? = nil, sticker: Int? = nil, clearSticker: Bool = false) async throws {
        guard signedIn else { throw AssessmentFailure.message("请先登录社区账号。") }
        guard target > 0, (1...5).contains(stars) else { throw RainError.response }
        let values = scores ?? Array(repeating: stars, count: 3)
        guard values.count == 3, values.allSatisfy({ (1...5).contains($0) }) else { throw RainError.response }
        let average = (Double(values.reduce(0,+)) * 10 / 3).rounded() / 10
        var body: RainJSON = [kind.single + "_id": target, "rating": average, "body": text, "scores": values]
        if let sticker, sticker > 0 { body["sticker_id"] = sticker }
        else if clearSticker { body["sticker_id"] = NSNull() }
        _ = try await request(kind.reviews, "POST", body)
    }
}

private struct RatedRow: Identifiable {
    let data: RainJSON
    var id: String { data.text("id") }
}

struct ReviewSort {
    var field = "avg"
    var ascending = false
    mutating func choose(_ key: String) {
        ascending = key == field && key != "mine" ? !ascending : false
        field = key
    }

    func keys(_ row: RainJSON, mine: Set<String>) -> [Double] {
        let rating = Double(row.text("avg_raw")) ?? Double(row.text("avg")) ?? 0
        let count = Double(row.text("n")) ?? 0
        let date = Double(row.text("last_at_raw")) ?? Double(row.text("last_at")) ?? 0
        let id = Double(row.text("id")) ?? 0
        let direction: Double = ascending ? -1 : 1
        switch field {
        case "new": return [direction * date, direction * id]
        case "count": return [direction * count, direction * rating, date, id]
        case "mine": return [mine.contains(row.text("id")) || row.flag("mine") ? 0 : 1, rating, count, date, id]
        default: return [direction * rating, direction * count, date, id]
        }
    }
}

struct NativeReviews: View {
    let kind: ReviewKind
    @EnvironmentObject private var session: CommunitySession
    @StateObject private var page = LifePage()
    @State private var search = ""
    @State private var sort = ReviewSort()
    @State private var adding = false
    @State private var importing = false
    @State private var filter = ""
    @State private var personal: [String: Int] = [:]
    @State private var ratingRevision = 0
    @State private var saving: String?
    @State private var ratingNotice: String?
    @State private var loginPrompt = false
    @State private var accountSheet = false
    @State private var listVersion = 0
    @State private var error: String?
    private var query: String {
        LifeAPI.path(kind.path, [
            "sort": sort.field == "mine" ? "avg" : sort.field, "dir": sort.ascending ? "asc" : "desc",
            "keyword": search.trimmingCharacters(in: .whitespacesAndNewlines),
            kind.teacher ? "subject" : "major": filter
        ])
    }
    private var filteredItems: [RatedRow] {
        let items = page.rows.map { RatedRow(data: $0.fields) }
        guard sort.field == "mine" else { return items }
        let mine = Set(personal.keys)
        return items.sorted { sort.keys($1.data, mine: mine).lexicographicallyPrecedes(sort.keys($0.data, mine: mine)) }
    }
    private var categoriesShown: [String] {
        let options = page.metadata.rows(kind.teacher ? "subjects" : "majors").map { $0.text("name") }
        return Set(options + (filter.isEmpty ? [] : [filter]) + filteredItems.flatMap(categories)).sorted()
    }

    private var loadKey: String { "\(query)-\(sort.field)-\(listVersion)-\(session.storageAccount)" }
    private var noResults: Bool { page.rows.isEmpty && !page.loading && page.error == nil && error == nil }

    private func entry(_ item: RatedRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink {
                NativeReviewDetail(kind: kind, item: item).onDisappear { listVersion += 1 }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.data.text("name")).font(.headline)
                        let subtitle = categories(item).joined(separator: " / ")
                        if !subtitle.isEmpty { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                        Text("\(item.data.text("n")) 条评价").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let avg = Double(item.data.text("avg")) {
                        Label(avg.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                    }
                }.padding(.vertical, 3)
            }
            .disabled(saving != nil)
            ratingControls(item)
        }
    }

    private var results: some View {
        List {
            if let error { Text(error); Button("重试") { Task { await loadPersonal() } } }
            if noResults { ContentUnavailableView("没有匹配的" + kind.name, systemImage: "magnifyingglass") }
            ForEach(filteredItems) { item in entry(item) }
            LifeFooter(page: page) { next in await load(next: next) }
        }
    }

    var body: some View {
        results
        .navigationTitle(kind.name + "评价")
        .searchable(text: $search, prompt: kind.teacher ? "搜索姓名或科目" : "搜索课程或专业")
        .toolbar { sortMenu }
        .task(id: String(listVersion) + ":" + session.storageAccount) {
            personal = [:]
            await loadPersonal()
        }
        .task(id: loadKey) {
            await load(debounce: !search.isEmpty)
        }
        .refreshable { await load(); await loadPersonal() }
        .alert("请先登录社区账号", isPresented: $loginPrompt) {
            Button("登录") { accountSheet = true }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $accountSheet) { NavigationStack { NativeCommunity() } }
        .alert("评分", isPresented: Binding(get: { ratingNotice != nil }, set: { if !$0 { ratingNotice = nil } })) {
            Button("好", role: .cancel) { ratingNotice = nil }
        } message: { Text(ratingNotice ?? "") }
        .sheet(isPresented: $importing) {
            ReviewComposer(initial: ReviewDraft(mode: .courseImport, target: "")) { _, names, _, _ in
                _ = try await session.request("/api/courses/import", "POST", ["text": names])
                await load()
            }
        }
        .sheet(isPresented: $adding) {
            ReviewEntryForm(kind: kind, initial: ["name": search]) { fields in
                _ = try await session.request(kind.path, "POST", fields)
                await load()
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            Section("排序 · 再点切换方向") {
                ForEach(["avg","count","new","mine"], id: \.self) { key in
                    let label = ["avg":"按评分","count":"按评价数","new":"按最新","mine":"未评价优先"][key] ?? ""
                    let suffix = key == "mine" ? " ✓" : sort.ascending ? " ↑" : " ↓"
                    Button(label + (sort.field == key ? suffix : "")) { sort.choose(key) }
                }
            }
            Picker(kind.teacher ? "科目" : "适用专业", selection: $filter) {
                Text("全部").tag("")
                ForEach(categoriesShown, id: \.self) { Text($0).tag($0) }
            }
            if !session.operatorOnly { Button("添加" + kind.name) { adding = true } }
            if !kind.teacher && session.admin { Button("批量导入课程") { importing = true } }
            CommunityAccountLink(title: "社区账号")
        } label: { Label("排序与操作", systemImage: "ellipsis.circle") }
    }

    private func ratingControls(_ item: RatedRow) -> some View {
        let score = personal[item.id] ?? 0
        let title = score == 0 ? "轻点评分" : "我的评分"
        return HStack(spacing: 0) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            ForEach(1...5, id: \.self) { star in
                ratingButton(item, star: star, selected: star <= score)
            }
            if saving == item.id { ProgressView().controlSize(.small) }
        }
    }

    private func ratingButton(_ item: RatedRow, star: Int, selected: Bool) -> some View {
        let label = "给" + item.data.text("name") + "评分 \(star) 星"
        return Button {
            guard session.signedIn else { loginPrompt = true; return }
            Task { await rate(item, stars: star) }
        } label: {
            Image(systemName: selected ? "star.fill" : "star")
                .foregroundStyle(.orange)
                .frame(minWidth: 36, minHeight: 44)
        }
        .buttonStyle(.borderless)
        .disabled(saving != nil)
        .accessibilityLabel(label)
    }

    private func loadPersonal() async {
        error = nil
        guard session.signedIn else { return }
        let account = session.storageAccount
        let revision = ratingRevision
        do {
            let profile = try await session.request("/api/me")
            guard session.signedIn, session.storageAccount == account, revision == ratingRevision, saving == nil else { return }
            let key = kind.teacher ? "reviews" : "course_reviews"
            personal = Dictionary((profile.rows(key)).compactMap { row -> (String, Int)? in
                let rating = ReviewKind.rounded(row)
                guard rating > 0 else { return nil }
                return (row.text(kind.single + "_id"), rating)
            }, uniquingKeysWith: { _, latest in latest })
        } catch { if !Task.isCancelled { self.error = error.toolboxMessage } }
    }

    private func rate(_ item: RatedRow, stars: Int) async {
        guard saving == nil, session.signedIn else { return }
        saving = item.id
        ratingRevision += 1
        defer { saving = nil; ratingRevision += 1 }
        let account = session.storageAccount
        do {
            let profile = try await session.request("/api/me")
            let own = try personalReview(kind: kind, target: item.id, profile: profile)
            guard session.signedIn, session.storageAccount == account else { return }
            guard let target = Int64(item.id), (1...5).contains(stars) else { throw RainError.response }
            if Double(own.text("rating")) == Double(stars) { personal[item.id] = stars; return }
            try await session.saveOwnReview(kind: kind, target: target, stars: stars, text: own.text("body"), sticker: ReviewKind.sticker(own))
            guard session.signedIn, session.storageAccount == account else { return }
            personal[item.id] = stars
            await load()
        } catch {
            if !Task.isCancelled, session.storageAccount == account {
                ratingNotice = error.toolboxMessage
            }
        }
    }

    private func categories(_ item: RatedRow) -> [String] {
        let raw = (kind.teacher ? ([item.data.text("subject")] + item.data.rows("subjects").map { $0.text("name") }).filter { !$0.isEmpty }.joined(separator: " / ") : item.data.text("majors"))
        return raw.components(separatedBy: CharacterSet(charactersIn: "，,、;/；")).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    private func load(next: Bool = false, debounce: Bool = false) async {
        // 未评价优先需要把本人记录与全部候选项合并，其余排序交给服务端分页。
        await page.load(session, path: query, key: kind.list, next: next, debounce: debounce,
                        minimum: sort.field == "mine" ? Int.max : 20)
    }
}

private struct ReviewEntryForm: View {
    let kind: ReviewKind
    let save: (RainJSON) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: CommunitySession
    @State private var fields: [String: String]
    @State private var busy = false
    @State private var error: String?

    init(kind: ReviewKind, initial: RainJSON, save: @escaping (RainJSON) async throws -> Void) {
        self.kind = kind
        self.save = save
        _fields = State(initialValue: Dictionary(uniqueKeysWithValues: ["name","subject","hours","score_parts","majors"].map { ($0, initial.text($0)) }))
    }

    var body: some View {
        NavigationStack {
            Form {
                if !session.signedIn { CommunityAccountLink(title: "登录社区账号") }
                ForEach(kind.teacher ? ["name","subject"] : ["name","hours","score_parts","majors"], id: \.self) { key in
                    TextField(["name":"名称","subject":"科目","hours":"课时","score_parts":"成绩构成","majors":"适用专业"][key] ?? key,
                              text: Binding(get: { fields[key] ?? "" }, set: { fields[key] = $0 }))
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(kind.name + "资料")
            .toolbar {
                Button("取消") { dismiss() }.disabled(busy)
                Button("保存") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            var payload: RainJSON = fields.filter { kind.teacher ? ["name","subject"].contains($0.key) : $0.key != "subject" }
                            if !kind.teacher, let hours = Int(fields["hours"] ?? "") { payload["hours"] = hours }
                            try await save(payload)
                            dismiss()
                        } catch { self.error = error.toolboxMessage }
                    }
                }.disabled(busy || !session.signedIn || (fields["name"] ?? "").count < 2)
            }
        }.interactiveDismissDisabled(busy)
    }
}

private struct ReviewDraft: Identifiable {
    enum Mode { case review, reply, report, courseImport }
    let id = UUID()
    let mode: Mode
    let target: String
    var rating = 0
    var text = ""
    var kind = ReviewKind(teacher: true)
    var scores = [0,0,0]
    var sticker: Int? = nil
}

private struct NativeReviewDetail: View {
    let kind: ReviewKind
    let item: RatedRow
    @EnvironmentObject private var session: CommunitySession
    @Environment(\.dismiss) private var dismiss
    @State private var ownReview: RainJSON = [:]
    @State private var ownLoaded = false
    @State private var subjectName = ""
    @State private var subjectPrompt = false
    @State private var removeSubject: String?
    @State private var detail: RainJSON = [:]
    @State private var error: String?
    @State private var draft: ReviewDraft?
    @State private var deletePath: String?
    @State private var editing = false
    @State private var busy = false

    var body: some View {
        List {
            if detail.isEmpty && error == nil { ProgressView("正在读取评价") }
            if let error { Text(error).foregroundStyle(.red); Button("重试") { Task { await load() } } }
            if !detail.isEmpty {
                Section {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(Double(detail.text("average"))?.formatted(.number.precision(.fractionLength(1))) ?? "暂无")
                                .font(.largeTitle.bold()).foregroundStyle(.primary)
                            Text("\(detail.text("rating_count")) 人评分").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 24)
                        VStack(spacing: 2) {
                            ForEach([5,4,3,2,1], id: \.self) { star in
                                HStack {
                                    Text("\(star) 星").font(.caption2)
                                    ProgressView(value: Double(detail.object("distribution").text(String(star))) ?? 0,
                                                 total: max(1, Double(detail.text("rating_count")) ?? 1)).tint(.orange)
                                }
                            }
                        }.frame(maxWidth: 190)
                    }
                    let info = detail.object(kind.single)
                    ForEach(kind.teacher ? ["subject"] : ["hours","score_parts","majors"], id: \.self) { key in
                        if !info.text(key).isEmpty {
                            LabeledContent(["subject":"科目","hours":"课时","score_parts":"成绩构成","majors":"适用专业"][key] ?? key, value: info.text(key))
                        }
                    }
                    if kind.teacher {
                        ForEach(info.rows("subjects").map(RatedRow.init)) { subject in
                            HStack {
                                Text(subject.data.text("name"))
                                Spacer()
                                if session.signedIn, session.canManage || info.text("created_by") == session.user.text("id") || subject.data.text("created_by") == session.user.text("id") {
                                    Button("删除科目", systemImage: "minus.circle", role: .destructive) { removeSubject = subject.id }
                                }
                            }
                        }
                        if session.signedIn { Button("添加科目", systemImage: "plus") { subjectPrompt = true } }
                    }
                    if session.signedIn {
                        Button {
                            let own = ownReview
                            draft = ReviewDraft(mode: .review, target: item.id, rating: ReviewKind.rounded(own),
                                                text: own.text("body"), kind: kind, scores: kind.values(own), sticker: ReviewKind.sticker(own))
                        } label: { Label(ownReview.isEmpty ? "添加评价" : "修改评分与评价", systemImage: "square.and.pencil") }
                        .disabled(!ownLoaded || busy)
                    } else { CommunityAccountLink(title: "登录后写评价") }
                }
                Section("评价") {
                    let reviews = detail.rows("reviews").map(RatedRow.init)
                    if reviews.isEmpty { Text("还没有评价").foregroundStyle(.secondary) }
                    ForEach(reviews) { review in reviewView(review) }
                }
            }
        }
        .disabled(busy)
        .alert("添加科目", isPresented: $subjectPrompt) {
            TextField("科目名称", text: $subjectName)
            Button("取消", role: .cancel) {}
            Button("添加") {
                Task {
                    do {
                        _ = try await session.request("/api/teachers/\(item.id)/subjects", "POST", ["name": subjectName.trimmingCharacters(in: .whitespacesAndNewlines)])
                        subjectName = ""
                        await load()
                    } catch { self.error = error.toolboxMessage }
                }
            }
        }
        .confirmationDialog("删除这个科目？", isPresented: Binding(get: { removeSubject != nil }, set: { if !$0 { removeSubject = nil } })) {
            if let id = removeSubject {
                Button("删除", role: .destructive) {
                    Task {
                        do { _ = try await session.request("/api/teachers/\(item.id)/subjects/\(id)", "DELETE"); await load() }
                        catch { self.error = error.toolboxMessage }
                    }
                }
            }
        }
        .navigationTitle(detail.object(kind.single).text("name").isEmpty ? item.data.text("name") : detail.object(kind.single).text("name"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: session.user.text("id")) { await load() }
        .refreshable { await load() }
        .toolbar {
            if !detail.object(kind.single).isEmpty && (session.canManage || (!kind.teacher && session.signedIn && detail.object(kind.single).text("created_by") == session.user.text("id"))) {
                Menu {
                    Button("编辑" + kind.name) { editing = true }
                    if session.admin { Button("删除" + kind.name, role: .destructive) { deletePath = kind.path + "/" + item.id } }
                } label: { Label("管理", systemImage: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $editing) {
            ReviewEntryForm(kind: kind, initial: detail.object(kind.single)) { fields in
                _ = try await session.request(kind.path + "/" + item.id, "PATCH", fields)
                await load()
            }
        }
        .sheet(item: $draft) { initial in
            ReviewComposer(initial: initial) { rating, text, scores, sticker in
                guard let target = Int64(initial.target) else { throw RainError.response }
                switch initial.mode {
                case .review:
                    try await session.saveOwnReview(kind: kind, target: target, stars: rating, text: text,
                                                    scores: scores, sticker: sticker, clearSticker: initial.sticker != nil && sticker == nil)
                case .reply:
                    _ = try await session.request(kind.replies, "POST", ["review_id": target, "body": text])
                case .courseImport:
                    return
                case .report:
                    _ = try await session.request("/api/reports", "POST", ["review_id": target, "reason": text])
                }
                await load()
            }
        }
        .confirmationDialog("确认删除所选内容及其关联回复？", isPresented: Binding(get: { deletePath != nil },
            set: { if !$0 { deletePath = nil } }), titleVisibility: .visible, presenting: deletePath) { path in
                Button("删除", role: .destructive) {
                    mutate {
                        _ = try await session.request(path, "DELETE")
                        if path == kind.path + "/" + item.id { dismiss() } else { await load() }
                    }
                }
        }
    }

    private func owns(_ row: RainJSON) -> Bool {
        session.signedIn && !row.text("user_id").isEmpty && row.text("user_id") == session.user.text("id")
    }

    private func reviewView(_ review: RatedRow) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                CommunityAvatar(row: review.data, size: 27)
                TitleChip(row: CommunityTitle.chip(review.data))
                Text(review.data.text("nickname")).font(.headline)
                Spacer()
                if let rating = Double(review.data.text("rating")), (1...5).contains(rating) {
                    Label(rating.formatted(.number.precision(.fractionLength(0...1))), systemImage: "star.fill").foregroundStyle(.orange)
                }
            }
            if !review.data.text("body").isEmpty { Text(review.data.text("body")).textSelection(.enabled) }
            if let id = ReviewKind.sticker(review.data) {
                PublishedSticker(id: id, version: Int(review.data.object("sticker").text("ver")) ?? 0)
            }
            ForEach(review.data.rows("replies").map(RatedRow.init)) { reply in
                HStack {
                    CommunityAvatar(row: reply.data, size: 22)
                    TitleChip(row: CommunityTitle.chip(reply.data))
                    Text(reply.data.text("nickname") + " · " + reply.data.text("body")).font(.subheadline).foregroundStyle(.secondary)
                    if owns(reply.data) || session.canManage {
                        Button { deletePath = kind.replies + "/" + reply.id } label: { Label("删除回复", systemImage: "trash").labelStyle(.iconOnly) }
                    }
                }.padding(.leading, 8)
            }
            HStack(spacing: 14) {
                if !session.operatorOnly {
                    Button {
                        mutate {
                            _ = try await session.request(kind.reviews + "/" + review.id + "/like", "POST", [:])
                            await load()
                        }
                    } label: { Label(review.data.text("likes"), systemImage: review.data.text("liked") == "1" ? "hand.thumbsup.fill" : "hand.thumbsup") }
                    .disabled(!session.signedIn)
                }
                if session.signedIn {
                    if !session.operatorOnly { Button("回复") { draft = ReviewDraft(mode: .reply, target: review.id) } }
                    Spacer()
                    if !session.operatorOnly && kind.teacher && !owns(review.data) { Button("举报") { draft = ReviewDraft(mode: .report, target: review.id) } }
                    if owns(review.data) || session.canManage {
                        Button("删除", role: .destructive) { deletePath = kind.reviews + "/" + review.id }
                    }
                }
            }.font(.footnote)
        }.padding(.vertical, 4).buttonStyle(.borderless)
    }
    private func load() async {
        do {
            ownLoaded = false
            if session.signedIn {
                let profile = try await session.request("/api/me")
                ownReview = try personalReview(kind: kind, target: item.id, profile: profile)
                ownLoaded = true
            } else { ownReview = [:] }
            let next = try await session.request(kind.path + "/" + item.id)
            try Task.checkCancellation()
            detail = next
            error = nil
        } catch { if !Task.isCancelled { self.error = error.toolboxMessage } }
    }
    private func mutate(_ action: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do { try await action() } catch { self.error = error.toolboxMessage }
        }
    }
}

private struct ReviewComposer: View {
    let initial: ReviewDraft
    let submit: (Int, String, [Int]?, Int?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rating: Int
    @State private var detailed: Bool
    @State private var scores: [Int]
    @State private var sticker: Int?
    @State private var text: String
    @State private var busy = false
    @State private var error: String?

    init(initial: ReviewDraft, submit: @escaping (Int, String, [Int]?, Int?) async throws -> Void) {
        self.initial = initial
        self.submit = submit
        _rating = State(initialValue: initial.rating)
        _detailed = State(initialValue: Set(initial.scores).count > 1)
        _scores = State(initialValue: initial.scores)
        _sticker = State(initialValue: initial.sticker)
        _text = State(initialValue: initial.text)
    }
    var body: some View {
        NavigationStack {
            Form {
                if initial.mode == .review {
                    Section("评分") {
                        Picker("方式", selection: $detailed) {
                            Text("快速").tag(false)
                            Text("分项").tag(true)
                        }.pickerStyle(.segmented)
                        if detailed {
                            ForEach(0..<3, id: \.self) { index in
                                VStack(alignment: .leading) {
                                    Text(initial.kind.labels[index]).font(.subheadline)
                                    StarInput(value: $scores[index])
                                }
                            }
                        } else {
                            StarInput(value: $rating)
                        }
                        NavigationLink {
                            StickerLibrary(selected: $sticker)
                        } label: {
                            HStack {
                                Label("我的表情包", systemImage: "face.smiling")
                                Spacer()
                                if let sticker { StickerImage(id: sticker).frame(width: 48, height: 48) }
                            }
                        }
                        if sticker != nil { Button("移除所选表情") { sticker = nil } }
                    }
                }
                Section(initial.mode == .review ? "评价内容（可选）" : initial.mode == .reply ? "回复内容" : initial.mode == .courseImport ? "课程名称（每行一门）" : "举报原因") {
                    TextEditor(text: $text).frame(minHeight: 120)
                    if initial.mode == .review { Text("\(text.count) / 2000").foregroundStyle(text.count > 2000 ? .red : .secondary) }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(initial.mode == .review ? "写评价" : initial.mode == .reply ? "回复" : initial.mode == .courseImport ? "批量导入课程" : "举报")
            .toolbar {
                Button("取消") { dismiss() }.disabled(busy)
                Button("提交") {
                    guard !busy else { return }
                    busy = true
                    error = nil
                    Task {
                        defer { busy = false }
                        do {
                            let value = detailed ? Int((Double(scores.reduce(0,+)) / 3).rounded()) : rating
                            try await submit(value, text.trimmingCharacters(in: .whitespacesAndNewlines), detailed ? scores : nil, sticker)
                            dismiss()
                        }
                        catch { self.error = error.toolboxMessage }
                    }
                }.disabled(busy || (initial.mode == .review && text.count > 2000) || (initial.mode == .review ? (detailed ? scores.contains(0) : rating == 0) : text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .interactiveDismissDisabled(busy)
    }
}

struct CommunityAccountLink: View {
    let title: String
    @EnvironmentObject private var features: FeatureSettings
    var body: some View {
        if !features.disabled.contains(.community) {
            NavigationLink(title) {
                if !features.disabled.contains(.community) { NativeCommunity() }
            }
        }
    }
}


private struct CommunityPersonalList: View {
    @EnvironmentObject private var session: CommunitySession
    @State private var rows: [RainJSON] = []
    @State private var error: String?
    @State private var loading = true
    private var file: URL {
        URL.applicationSupportDirectory.appending(path: "CommunityCache", directoryHint: .isDirectory)
            .appending(path: session.storageAccount + "-reviews.json")
    }
    var body: some View {
        List {
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(.secondary); Button("重试") { Task { await load() } } }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                VStack(alignment: .leading, spacing: 6) {
                    Text(row.text("teacher_name").isEmpty ? row.text("course_name") : row.text("teacher_name")).font(.headline)
                    Text(row.text("body").isEmpty ? row.text("reason").isEmpty ? row.text("message") : row.text("reason") : row.text("body"))
                    if !row.text("status").isEmpty { Text(row.text("status")).font(.caption).foregroundStyle(.secondary) }
                    if let date = row.timestamp("created_at") { Text(date.formatted()).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if !loading, error == nil, rows.isEmpty { Text("暂无记录") }
        }
        .navigationTitle("我的评价")
        .task {
            if let data = try? Data(contentsOf: file), let cached = try? JSONSerialization.jsonObject(with: data) as? [RainJSON] { rows = cached }
            await load()
        }
        .refreshable { await load() }
    }
    private func load() async {
        loading = rows.isEmpty
        defer { loading = false }
        do {
            let result = try await session.request("/api/me")
            let values = result.rows("reviews") + result.rows("course_reviews")
            try Task.checkCancellation()
            rows = values
            error = nil
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: values).write(to: file, options: [.atomic, .completeFileProtection])
        } catch { if !Task.isCancelled { self.error = error.toolboxMessage } }
    }
}


// The private profile contains the full review history, including entries outside the public detail page.
private func personalReview(kind: ReviewKind, target: String, profile: RainJSON) throws -> RainJSON {
    let key = kind.teacher ? "reviews" : "course_reviews"
    guard let rows = profile[key] as? [RainJSON] else { throw RainError.response }
    return rows.first { $0.text(kind.single + "_id") == target } ?? [:]
}
