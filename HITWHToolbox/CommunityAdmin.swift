import SwiftUI

struct CommunityAdmin: View {
    @EnvironmentObject private var session: CommunitySession
    typealias Request = (String, String, RainJSON?) async throws -> RainJSON
    let request: Request
    @Environment(\.dismiss) private var dismiss
    @State private var verified = false
    @State private var loading = true
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            Group {
                if verified && session.canManage {
                    List {
                        ForEach(AdminSection.allCases.filter { session.admin || $0 == .feedback || $0 == .stats }) { section in
                            NavigationLink(section.rawValue) { CommunityModeration(section: section, request: request) }
                                .badge(section == .feedback ? session.pendingFeedback : section == .reports ? session.pendingReports : 0)
                        }
                        Section("运营管理") {
                            NavigationLink("称号管理") { StaffTitles().id(session.storageAccount) }
                            NavigationLink("投票管理") { IdeaPage() }
                            NavigationLink("老师档案与评价") { NativeReviews(kind: ReviewKind(teacher: true)) }
                            NavigationLink("课程档案与评价") { NativeReviews(kind: ReviewKind(teacher: false)) }
                            NavigationLink("生活点评管理") { LifeAdmin() }
                        }
                        if session.admin {
                            Section {
                                Link("原站审核后台", destination: URL(string: "https://jumaoqaq.pages.dev/admin")!)
                            } footer: {
                                Text("批量发券和流水查询请使用原站后台，需相应管理权限。")
                            }
                        }
                    }
                } else if loading {
                    ProgressView("正在验证管理员权限")
                } else {
                    ContentUnavailableView {
                        Label("无法进入管理后台", systemImage: "person.badge.shield.exclamationmark")
                    } description: {
                        Text(error ?? "当前社区账号需要管理员权限。")
                    } actions: {
                        Button("重新验证") { retry += 1 }
                    }
                }
            }
            .navigationTitle("社区管理后台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .id(session.storageAccount + (session.admin ? "-full" : "-limited"))
            .task(id: retry) {
                loading = true
                defer { loading = false }
                do {
                    try await session.refresh()
                    verified = session.canManage
                    error = verified ? nil : "当前社区账号需要管理员权限。"
                } catch {
                    verified = false
                    if !Task.isCancelled { self.error = error.toolboxMessage }
                }
            }
        }
    }
}

private enum AdminSection: String, CaseIterable, Identifiable {
    case feedback = "用户反馈"
    case reports = "举报处理"
    case users = "成员管理"
    case stats = "使用统计"

    var id: Self { self }
    var path: String {
        switch self {
        case .feedback: "/api/feedback"
        case .reports: "/api/reports"
        case .users: "/api/users"
        case .stats: "/api/stats/overview"
        }
    }

    var key: String {
        switch self {
        case .feedback: "feedback"
        case .reports: "reports"
        case .users: "users"
        case .stats: "days"
        }
    }
}

private struct AdminRow: Identifiable {
    let data: RainJSON
    var id: String { data.text("id").isEmpty ? data.text("day") : data.text("id") }
}

private struct AdminAction: Identifiable {
    let title: String
    let path: String
    let method: String
    let field: String?
    var id: String { path + method }
}

private struct CommunityModeration: View {
    let section: AdminSection
    let request: CommunityAdmin.Request
    @State private var rows: [AdminRow] = []
    @State private var overview: RainJSON = [:]
    @State private var loading = true
    @State private var sending = false
    @State private var error: String?
    @State private var action: AdminAction?
    @EnvironmentObject private var session: CommunitySession
    @State private var granting: AdminRow?
    @State private var editor: AdminAction?
    @State private var revision = UUID()
    @State private var bin = false
    @State private var search = ""
    @State private var page = 1
    private var pages: Int { max(1, overview.countValue("total_pages")) }
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var memberPath: String { MemberQuery.path(page: page, search: query) }

    private var pagination: some View {
        VStack(spacing: 12) {
            LabeledContent("共 " + overview.text("total") + " 人", value: "第 \(page) / \(pages) 页")
            HStack {
                Button("首页") { page = 1 }.disabled(page <= 1)
                Spacer()
                Button("上一页") { page -= 1 }.disabled(page <= 1)
                Spacer()
                Button("下一页") { page += 1 }.disabled(page >= pages)
                Spacer()
                Button("末页") { page = pages }.disabled(page >= pages)
            }.buttonStyle(.borderless).disabled(loading)
        }
    }

    var body: some View {
        List {
            if section == .feedback || section == .reports {
                Toggle("回收站", isOn: $bin).onChange(of: bin) { _, _ in Task { await load() } }
            }
            if let error { Text(error).foregroundStyle(.secondary); Button("重试") { Task { await load() } } }
            if loading { ProgressView("正在读取") }
            if !loading && rows.isEmpty && error == nil && section != .stats {
                Text("暂无记录。").foregroundStyle(.secondary)
            }
            if section == .stats, !overview.isEmpty {
                Section("用户与活跃情况") {
                    LabeledContent("用户数", value: overview.object("users").text("total"))
                    LabeledContent("近 30 天活跃用户", value: overview.text("active30"))
                    LabeledContent("今日 App / 网页", value: overview.object("today").text("app") + " / " + overview.object("today").text("web"))
                }
            }
            if section == .users, !overview.isEmpty { pagination }
            ForEach(rows) { row in
                if bin {
                    Section("回收站") {
                        if section == .feedback { feedbackSource(row) }
                        Text(row.data.text(section == .reports ? "reason" : "body"))
                        ForEach(row.data.rows("replies").map { AdminRow(data: $0) }) { reply in Text(reply.data.text("body")) }
                        Button("恢复") { Task { try? await perform(AdminAction(title: "恢复", path: "\(section.path)/\(row.id)/restore", method: "POST", field: nil), body: nil) } }
                    }
                } else { switch section {
                case .feedback:
                    Section(row.data.text("nickname").isEmpty ? "用户反馈" : row.data.text("nickname")) {
                        feedbackSource(row)
                        Text(row.data.text("body"))
                        ForEach(row.data.rows("images").prefix(3).map { $0.text("key") }, id: \.self) { key in
                            AdminPhoto(key: key)
                        }
                        if session.admin && row.data.countValue("tickets_granted") > 0 {
                            Text("已发券 " + row.data.text("tickets_granted") + " 张")
                        } else if session.admin && row.data.countValue("user_id") > 0 {
                            Button("发兑换券") { granting = row }
                        }
                        ForEach(row.data.rows("replies").map { AdminRow(data: $0) }) { reply in
                            Text(reply.data.text("nickname") + "： " + reply.data.text("body")).font(.footnote)
                            ReplyImages(row:reply.data)
                        }
                        Button("回复") {
                            editor = AdminAction(title: "回复反馈", path: "/api/feedback/\(row.id)/reply", method: "POST", field: "body")
                        }
                        Button("移到回收站", role: .destructive) {
                            action = AdminAction(title: "移到回收站，保留对话记录", path: "/api/feedback/\(row.id)", method: "DELETE", field: nil)
                        }
                    }
                case .reports:
                    Section(row.data.text("teacher_name").isEmpty ? "举报" : row.data.text("teacher_name")) {
                        Text(row.data.text("reason"))
                        let content = row.data.text("review_body")
                        if !content.isEmpty { Text(content).foregroundStyle(.secondary) }
                        ForEach(row.data.rows("replies").map { AdminRow(data: $0) }) { reply in Text(reply.data.text("nickname") + "：" + reply.data.text("body")) }
                        Button("回复举报") { editor = AdminAction(title: "回复举报", path: "/api/reports/\(row.id)/reply", method: "POST", field: "body") }
                        Button("处理完并移到回收站") {
                            action = AdminAction(title: "将此举报标记为已处理", path: "/api/reports/\(row.id)", method: "DELETE", field: nil)
                        }
                        if let reviewID = Int64(row.data.text("review_id")) {
                            Button("删除被举报评价", role: .destructive) {
                                action = AdminAction(title: "删除被举报的评价", path: "/api/reviews/\(reviewID)", method: "DELETE", field: nil)
                            }
                        }
                    }
                case .users:
                    Section(row.data.text("nickname")) {
                        HStack {
                            CommunityAvatar(row: row.data, size: 38)
                            TitleChip(row: CommunityTitle.chip(row.data))
                            LabeledContent("编号", value: row.data.text("seq"))
                        }
                        LabeledContent("状态", value: row.data.text("status") == "active" ? "正常" : "已限制（" + row.data.text("status") + "）")
                        if session.admin, let id = Int(row.id), id > 0 {
                            NavigationLink {
                                CommunityChat(memberID: id, nickname: row.data.text("nickname"))
                                    .id(session.storageAccount)
                            } label: { Label("发消息", systemImage: "bubble.left.and.bubble.right") }
                        }
                        Button("重置密码") {
                            editor = AdminAction(title: "重置 " + row.data.text("nickname") + " 的密码",
                                                 path: "/api/users/\(row.id)/password", method: "POST", field: "password")
                        }
                        Button("删除账号", role: .destructive) {
                            action = AdminAction(title: "删除账号 " + row.data.text("nickname") + " 及关联数据",
                                                 path: "/api/users/\(row.id)", method: "DELETE", field: nil)
                        }
                    }
                case .stats:
                    LabeledContent(row.id, value: row.data.text("dau"))
                }
                }
            }
        }
        .modifier(AdminMemberSearch(enabled: section == .users, search: $search))
        .disabled(sending)
        .navigationTitle(section.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: search) { _,_ in page = 1 }
        .task(id: section == .users ? memberPath : section.path) {
            if section == .users && !query.isEmpty {
                rows = []
                loading = true
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await load()
        }
        .refreshable { await load() }
        .confirmationDialog(action?.title ?? "", isPresented: Binding(
            get: { action != nil },
            set: { if !$0 { action = nil } }
        ), titleVisibility: .visible, presenting: action) { pending in
            Button("确认", role: pending.path.contains("/reports/") ? nil : .destructive) {
                Task { try? await perform(pending, body: nil) }
            }
        }
        .sheet(item: $granting) { row in
            TicketGrant(name: row.data.text("nickname")) { number, reason in
                try await perform(AdminAction(title: "发兑换券", path: "/api/feedback/\(row.id)/tickets", method: "POST", field: nil),
                                  body: ["amount": number, "reason": reason])
            }
        }
        .sheet(item: $editor) { pending in
            AdminEditor(action: pending) { value, images in
                guard let field = pending.field else { return }
                var body: RainJSON = [field:value]
                if pending.path.hasPrefix("/api/feedback/") { try CommunityImages.add(images,to:&body) }
                try await perform(pending, body: body)
            }
        }
    }

    private func feedbackSource(_ row: AdminRow) -> some View {
        let source = ["ios": "iOS", "android": "Android", "web": "网页"][row.data.text("source")] ?? "未知"
        return Text("来源 · " + source).font(.caption).foregroundStyle(.secondary)
    }

    private func load() async {
        guard session.canManage && (session.admin || section == .feedback || section == .stats) else { return }
        let id = UUID()
        revision = id
        rows = []
        loading = true
        defer { if revision == id { loading = false } }
        do {
            let path = section == .users ? memberPath : section.path + (bin ? "?bin=1" : "")
            let result = try await request(path, "GET", nil)
            guard revision == id, !Task.isCancelled else { return }
            overview = result
            if section == .users && page > pages { page = pages; return }
            rows = result.rows(section.key).map { AdminRow(data: $0) }.filter {
                section == .stats ? !$0.id.isEmpty : Int64($0.id) != nil
            }
            self.error = nil
        } catch {
            if revision == id && !Task.isCancelled { self.error = error.toolboxMessage }
        }
    }

    private func perform(_ action: AdminAction, body: RainJSON?) async throws {
        sending = true
        defer { sending = false }
        do {
            _ = try await request(action.path, action.method, body)
            await load()
            await session.updateBadges()
        } catch {
            self.error = error.toolboxMessage
            throw error
        }
    }
}

private struct AdminEditor: View {
    let action: AdminAction
    let submit: (String,[Data]) async throws -> Void
    @State private var images: [Data] = []
    @State private var processing = false
    private var feedback: Bool { action.path.hasPrefix("/api/feedback/") && action.path.hasSuffix("/reply") }
    @Environment(\.dismiss) private var dismiss
    @State private var value = ""
    @State private var error: String?
    @State private var sending = false

    var body: some View {
        NavigationStack {
            Form {
                if action.field == "password" {
                    SecureField("新密码（至少 8 位）", text: $value)
                } else {
                    if feedback { FeedbackPhotos(images:$images,processing:$processing,imageOnlyAllowed:false) }
                    Section("回复内容") {
                        TextEditor(text: $value).frame(minHeight: 100).accessibilityLabel("回复内容")
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(action.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(sending) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("提交") {
                        Task {
                            sending = true
                            defer { sending = false }
                            do {
                                try await submit(action.field == "password" ? value : value.trimmingCharacters(in: .whitespacesAndNewlines), images)
                                dismiss()
                            } catch { self.error = error.toolboxMessage }
                        }
                    }
                    .disabled(sending || processing || (action.field == "password" ? value.utf16.count < 8
                              : value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || value.utf16.count > 500))
                }
            }
            .interactiveDismissDisabled(sending)
        }
    }
}

private struct AdminMemberSearch: ViewModifier {
    let enabled: Bool
    @Binding var search: String
    func body(content: Content) -> some View {
        if enabled { content.searchable(text: $search, prompt: "搜索昵称或编号") }
        else { content }
    }
}
