import SwiftUI

enum MemberQuery {
    static func path(page: Int, search: String) -> String {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return LifeAPI.path("/api/users", ["page": String(max(1, page)), "q": q.hasPrefix("#") ? String(q.dropFirst()) : q])
    }
}

struct Conversation {
    let memberID: Int?
    var path: String { memberID.map { "/api/users/\($0)/messages" } ?? "/api/messages" }

    func canWrite(admin: Bool, response: RainJSON) -> Bool {
        memberID == nil ? response.flag("can_reply") : admin
    }

    func payload(_ draft: String) -> RainJSON? {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...1000).contains(body.utf16.count) else { return nil }
        return ["body":body]
    }
}

struct CommunityChat: View {
    let memberID: Int?
    let nickname: String
    @EnvironmentObject private var session: CommunitySession
    @State private var rows: [RainJSON] = []
    @State private var canReply = false
    @State private var draft = ""
    @State private var error: String?
    @State private var loading = true
    @State private var busy = false
    @State private var revision = UUID()
    @State private var scroll = UUID()
    private var chat: Conversation { Conversation(memberID: memberID) }
    private var allowed: Bool { memberID == nil ? session.signedIn : session.admin }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if loading { ProgressView() }
                    if let error {
                        Text(error).foregroundStyle(.secondary)
                        Button("重新加载") { Task { await load() } }
                    } else if rows.isEmpty && !loading {
                        Text(canReply ? "开始新会话" : "暂无管理员消息").foregroundStyle(.secondary)
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        bubble(row)
                    }
                    Color.clear.frame(height: 1).id("end")
                }.padding()
            }
            .onChange(of: scroll) { _,_ in proxy.scrollTo("end", anchor: .bottom) }
            .refreshable { await load() }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                if canReply && allowed {
                    HStack(alignment: .bottom) {
                        TextField(memberID == nil ? "回复管理员" : "输入私信", text: $draft, axis: .vertical)
                            .textFieldStyle(.roundedBorder).lineLimit(1...5)
                        Button("发送") { send() }.buttonStyle(.borderedProminent)
                            .disabled(busy || chat.payload(draft) == nil)
                    }.disabled(busy)
                    if draft.utf16.count > 900 {
                        Text("\(draft.utf16.count) / 1000").font(.caption)
                            .foregroundStyle(draft.utf16.count > 1000 ? Color.red : .secondary)
                    }
                } else if !loading && error == nil {
                    Text("收到管理员的私信后即可回复。").font(.footnote).foregroundStyle(.secondary)
                }
            }.padding().background(.bar)
        }
        .navigationTitle(memberID == nil ? "管理员私信" : nickname)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func bubble(_ row: RainJSON) -> some View {
        let fromAdmin = row.flag("from_admin")
        let mine = fromAdmin == (memberID != nil)
        return HStack {
            if mine { Spacer(minLength: 36) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 5) {
                HStack {
                    Text(mine ? "我" : fromAdmin ? "管理员" : nickname)
                    if let date = row.timestamp("created_at") { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                }.font(.caption).foregroundStyle(.secondary)
                Text(row.text("body")).textSelection(.enabled).padding(12)
                    .background(mine ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 16))
            }
            if !mine { Spacer(minLength: 36) }
        }
    }

    private func load() async {
        guard allowed else { rows = []; canReply = false; loading = false; return }
        let id = UUID()
        revision = id
        defer { if id == revision { loading = false } }
        do {
            let data = try await session.request(chat.path)
            guard id == revision, allowed, !Task.isCancelled else { return }
            rows = data.rows("messages")
            canReply = chat.canWrite(admin: session.admin, response: data)
            error = nil
            scroll = UUID()
        } catch { if id == revision && !Task.isCancelled { self.error = error.toolboxMessage } }
    }

    private func send() {
        guard allowed, canReply, !busy, let body = chat.payload(draft) else { return }
        let account = session.storageAccount
        busy = true
        Task {
            defer { busy = false }
            guard account == session.storageAccount, allowed else { return }
            do {
                _ = try await session.request(chat.path, "POST", body)
                draft = ""
                await load()
            } catch { self.error = error.toolboxMessage }
        }
    }
}

struct CommunityInbox: View {
    @EnvironmentObject private var session: CommunitySession
    @State private var items: [RainJSON] = []
    @State private var loading = true
    @State private var clearing = false
    @State private var confirm = false
    @State private var error: String?
    @State private var revision = UUID()
    private var visible: [RainJSON] { items.filter(session.showMessage) }
    private var file: URL {
        URL.applicationSupportDirectory.appending(path: "CommunityCache", directoryHint: .isDirectory)
            .appending(path: session.storageAccount + "-messages.json")
    }

    var body: some View {
        List {
            NavigationLink { CommunityChat(memberID: nil, nickname: "管理员") } label: {
                Label("管理员私信", systemImage: "bubble.left.and.bubble.right")
            }
            if loading || clearing { ProgressView() }
            if let error {
                Text(error).foregroundStyle(.secondary)
                Button("重试") { Task { await load() } }
            } else if visible.isEmpty && !loading {
                ContentUnavailableView("暂无消息", systemImage: "bell")
            }
            ForEach(Array(visible.enumerated()), id: \.offset) { _, row in
                switch row.text("src") {
                case "tk","ti":
                    NavigationLink { CommunityTitles() } label: { content(row) }
                case "dm":
                    NavigationLink { CommunityChat(memberID: nil, nickname: "管理员") } label: { content(row) }
                default: content(row)
                }
            }
        }
        .navigationTitle("消息")
        .disabled(clearing)
        .toolbar {
            Button("清空", role: .destructive) { confirm = true }.disabled(clearing || loading || items.isEmpty)
            Menu {
                Toggle("回复提醒", isOn: Binding(get: { session.badges["mute_reply"] != 1 }, set: { _ in session.toggleMute("reply") }))
                Toggle("点赞提醒", isOn: Binding(get: { session.badges["mute_like"] != 1 }, set: { _ in session.toggleMute("like") }))
            } label: { Label("提醒设置", systemImage: "bell") }
        }
        .confirmationDialog("清空全部消息？", isPresented: $confirm, titleVisibility: .visible) {
            Button("清空消息", role: .destructive) { clear() }
        } message: { Text("清空后旧通知无法恢复。评价、回复、反馈、举报和私信原文会保留。") }
        .task {
            if items.isEmpty, let data = try? Data(contentsOf: file),
               let cached = try? JSONSerialization.jsonObject(with: data) as? [RainJSON] { items = cached }
            await load()
        }
        .refreshable { await load() }
    }

    private func content(_ row: RainJSON) -> some View {
        let src = row.text("src")
        let body = ["body","reason","message"].map { row.text($0) }.first { !$0.isEmpty } ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            Group {
                switch src {
                case "fr": Label("管理员回复了你的反馈", systemImage:"bubble.left.and.text.bubble.right")
                case "tk": Label("发给你 " + row.text("amount") + " 张兑换券", systemImage: "ticket.fill")
                case "ti": Label("获得称号 " + row.text("title_name"), systemImage: "medal.fill")
                case "dm": Label(row.flag("from_admin") ? "管理员 · 回复管理员" : "我", systemImage: "bubble.left.fill")
                default:
                    if let name = ["teacher_name","course_name","title"].map({ row.text($0) }).first(where: { !$0.isEmpty }) { Text(name) }
                }
            }.font(.headline)
            if !body.isEmpty { Text(body) }
            if src == "fr" { ReplyImages(row:row) }
            if !row.text("status").isEmpty { Text(row.text("status")).font(.caption).foregroundStyle(.secondary) }
            if let date = row.timestamp("created_at") { Text(date.formatted()).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func load(afterClear: Bool = false) async {
        guard session.signedIn, !clearing || afterClear else { return }
        let id = UUID()
        revision = id
        loading = items.isEmpty
        defer { if revision == id { loading = false } }
        do {
            let result = try await session.request("/api/notifications")
            guard revision == id, !Task.isCancelled else { return }
            guard let next = result["items"] as? [RainJSON] else { throw RainError.response }
            items = next
            session.markRead(next)
            error = nil
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: next).write(to: file, options: [.atomic, .completeFileProtection])
        } catch { if revision == id && !Task.isCancelled { self.error = error.toolboxMessage } }
    }

    private func clear() {
        guard !clearing, session.signedIn else { return }
        let account = session.storageAccount
        let cache = file
        revision = UUID()
        clearing = true
        Task {
            defer { clearing = false }
            guard session.storageAccount == account else { return }
            do {
                let response = try await session.request("/api/notifications", "DELETE")
                guard session.storageAccount == account else { return }
                let stamp = response.countValue("cleared_at")
                items = []
                session.markRead([["created_at":stamp > 0 ? stamp : Int(Date().timeIntervalSince1970 * 1000)]])
                if FileManager.default.fileExists(atPath: cache.path) { try FileManager.default.removeItem(at: cache) }
                await load(afterClear: true)
                await session.updateBadges()
            } catch { self.error = error.toolboxMessage }
        }
    }
}
