import SwiftUI

enum MajorAPI {
    static func list(_ search: String, college: String, sort: String, mine: Bool) -> String {
        LifeAPI.path("/api/majors", ["keyword": search.trimmingCharacters(in: .whitespacesAndNewlines),
            "college": college, "sort": sort, "filter": mine ? "mine" : ""])
    }
    static func review(_ id: Int, _ score: Int, _ text: String) -> RainJSON? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id > 0, (1...5).contains(score), (1...500).contains(body.utf16.count) else { return nil }
        return ["major_id": id, "rating": score, "body": body]
    }
    static func report(_ id: Int, _ text: String) -> RainJSON? {
        let reason = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id > 0, (1...200).contains(reason.utf16.count) else { return nil }
        return ["target_type": "review", "target_id": id, "reason": reason]
    }
}

struct MajorReviews: View {
    @EnvironmentObject private var session: CommunitySession
    @StateObject private var page = LifePage()
    @State private var keyword = ""
    @State private var college = ""
    @State private var order = "default"
    @State private var mine = false
    @State private var revision = 0
    private var path: String { MajorAPI.list(keyword, college: college, sort: order, mine: mine) }
    private var colleges: [String] { page.metadata["colleges"] as? [String] ?? [] }

    var body: some View {
        List {
            Section {
                Picker("学院", selection: $college) {
                    Text("全部学院").tag("")
                    ForEach(colleges.contains(college) || college.isEmpty ? colleges : [college] + colleges, id: \.self) {
                        Text($0).tag($0)
                    }
                }
                if session.signedIn { Toggle("我评过的", isOn: $mine) }
                else { CommunityAccountLink(title: "登录后写评价、查看我的评分") }
            }
            if !page.loading && page.error == nil && page.rows.isEmpty {
                ContentUnavailableView("没有匹配的专业", systemImage: "graduationcap",
                                       description: Text("请更换关键词或学院，也可以清除筛选条件。"))
                Button("清除筛选") { keyword = ""; college = ""; order = "default"; mine = false }
            }
            Section("本科专业 · \(page.metadata.countValue("total"))") {
                ForEach(page.rows) { item in
                    NavigationLink {
                        MajorDetail(item: item) { revision += 1 }
                    } label: { MajorSummary(item: item) }
                }
                LifeFooter(page: page) { await load($0) }
            }
        }
        .navigationTitle("专业评价")
        .searchable(text: $keyword, prompt: "搜专业名称或学院")
        .toolbar {
            Menu {
                Picker("排序", selection: $order) {
                    Text("默认排序").tag("default")
                    Text("评分最高").tag("avg")
                    Text("评价最多").tag("count")
                    Text("最新评价").tag("new")
                    Text("还没人评").tag("unrated")
                }
            } label: { Label("排序", systemImage: "arrow.up.arrow.down") }
        }
        .task(id: path + "#\(revision)") { await load(false) }
        .refreshable { await load(false) }
    }
    private func load(_ next: Bool) async {
        await page.load(session, path: path, key: "majors", next: next, debounce: !next && !keyword.isEmpty)
    }
}

private struct MajorSummary: View {
    let item: LifeRecord
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.headline)
                Text(item.fields.text("college")).font(.subheadline).foregroundStyle(.secondary)
                if item.score > 0 { Text("我的评分 \(item.score) 星").font(.caption).foregroundStyle(.tint) }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                if let avg = Double(item.fields.text("avg")), item.fields.countValue("count") > 0 {
                    Label(String(format: "%.1f", avg), systemImage: "star.fill").font(.headline).foregroundStyle(.orange)
                }
                Text("\(item.fields.countValue("count")) 条评价").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }
}

private struct MajorDraft: Identifiable {
    let id = UUID()
    var report: Int?
    var score = 0
    var text = ""
}

private struct MajorDetail: View {
    let item: LifeRecord
    let changed: () -> Void
    @EnvironmentObject private var session: CommunitySession
    @StateObject private var page = LifePage()
    @State private var sort = "new"
    @State private var draft: MajorDraft?
    @State private var deleting: Int?
    @State private var saving = false
    @State private var notice = ""
    private var major: LifeRecord { LifeRecord(page.metadata.object("major")) ?? item }
    private var own: LifeRecord? { LifeRecord(page.metadata.object("my_review")) }

    var body: some View {
        List {
            Section {
                MajorSummary(item: major)
                if let distribution = major.fields["distribution"] as? [Int], distribution.count == 5 {
                    ForEach((1...5).reversed(), id: \.self) { star in
                        let n = distribution[star - 1]
                        HStack {
                            Text("\(star) 星")
                            ProgressView(value: Double(n), total: Double(max(1, distribution.reduce(0,+)))).tint(.orange)
                            Text("\(n)").monospacedDigit()
                        }.font(.caption).accessibilityElement(children: .combine)
                    }
                }
            }
            if !page.metadata.isEmpty {
                Section("我的评价") {
                    if !session.signedIn { CommunityAccountLink(title: "登录后写评价") }
                    else if let own {
                        Text(own.text).textSelection(.enabled)
                        HStack {
                            Button("修改") { draft = MajorDraft(score: own.fields.countValue("rating"), text: own.text) }
                            Spacer()
                            Button("删除", role: .destructive) { deleting = own.id }
                        }.buttonStyle(.borderless)
                    } else if major.score > 0 {
                        Text("原评价已下架，不能重复提交。").foregroundStyle(.secondary)
                    } else {
                        Button("写评价", systemImage: "square.and.pencil") { draft = MajorDraft() }
                    }
                }
            }
            Section {
                Picker("评价排序", selection: $sort) {
                    Text("最新评价").tag("new")
                    Text("评分最高").tag("high")
                }.pickerStyle(.segmented)
                ForEach(page.rows) { review in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(review.fields.flag("mine") ? "我" : review.fields.text("nickname")).fontWeight(.medium)
                            Spacer()
                            Label(review.fields.text("rating"), systemImage: "star.fill").foregroundStyle(.orange)
                        }
                        Text(review.text).textSelection(.enabled)
                        HStack {
                            if let date = review.fields.timestamp("updated_at") ?? review.fields.timestamp("created_at") {
                                Text(date, style: .date).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if session.signedIn && !review.fields.flag("mine") && own?.id != review.id {
                                Button("举报") { draft = MajorDraft(report: review.id) }.buttonStyle(.borderless)
                            }
                        }.font(.caption)
                    }.padding(.vertical, 5)
                }
                if !page.loading && page.error == nil && page.rows.isEmpty { Text("还没有评价").foregroundStyle(.secondary) }
                LifeFooter(page: page) { await load($0) }
            }
        }
        .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
        .disabled(saving)
        .task(id: sort) { await load(false) }
        .refreshable { await load(false) }
        .sheet(item: $draft) { draft in
            MajorEditor(draft: draft, majorID: item.id) {
                if draft.report != nil { notice = "举报已提交，感谢反馈。" }
                else { changed(); Task { await load(false) } }
            }
        }
        .confirmationDialog("删除这条专业评价？评分和文字将一起删除，无法恢复。", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { id in
            Button("确认删除", role: .destructive) {
                guard !saving, session.signedIn, own?.id == id else { return }
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        _ = try await session.request("/api/majors/reviews/\(id)", "DELETE")
                        changed()
                        await load(false)
                    } catch { notice = error.toolboxMessage }
                }
            }
        }
        .alert("专业评价", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) {
            Button("好") { notice = "" }
        } message: { Text(notice) }
    }
    private func load(_ next: Bool) async {
        await page.load(session, path: "/api/majors/\(item.id)?sort=" + sort, key: "reviews", next: next)
    }
}

private struct MajorEditor: View {
    @EnvironmentObject private var session: CommunitySession
    @Environment(\.dismiss) private var dismiss
    @State var draft: MajorDraft
    let majorID: Int
    let saved: () -> Void
    @State private var saving = false
    @State private var errorText = ""
    private var bodyData: RainJSON? {
        if let id = draft.report { return MajorAPI.report(id, draft.text) }
        return MajorAPI.review(majorID, draft.score, draft.text)
    }
    var body: some View {
        NavigationStack {
            Form {
                if draft.report == nil {
                    Section("总体评分") { LifeStars(score: draft.score) { draft.score = $0 } }
                }
                Section {
                    TextField(draft.report == nil ? "说说课程、实习或就业体验" : "请说明举报原因",
                              text: $draft.text, axis: .vertical).lineLimit(5...14)
                } footer: {
                    Text("\(draft.text.utf16.count) / \(draft.report == nil ? 500 : 200)")
                }
                if !errorText.isEmpty { Text(errorText).foregroundStyle(.red) }
            }
            .navigationTitle(draft.report == nil ? "专业评价" : "举报评价").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.report == nil ? "发布" : "提交") {
                        guard let data = bodyData, session.signedIn, !saving else { return }
                        saving = true
                        Task {
                            defer { saving = false }
                            do {
                                _ = try await session.request(draft.report == nil ? "/api/majors/reviews" : "/api/majors/reports", "POST", data)
                                dismiss()
                                saved()
                            } catch { errorText = error.toolboxMessage }
                        }
                    }.disabled(bodyData == nil)
                }
            }.disabled(saving)
        }.interactiveDismissDisabled(saving)
    }
}
