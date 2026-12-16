import SwiftUI

enum LifeSheet: Identifiable {
    case account
    case editor(LifeEdit)
    var id: String {
        switch self { case .account: "account"; case .editor(let mode): mode.title }
    }
}

struct LifeAccount: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: CommunitySession
    var body: some View {
        NavigationStack {
            NativeCommunity().toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
            }
        }.onChange(of: session.signedIn) { _, signed in if signed { dismiss() } }
    }
}

struct LifeList: View {
    @EnvironmentObject private var session: CommunitySession
    @StateObject private var page = LifePage()
    @State private var query = LifeQuery()
    @State private var sheet: LifeSheet?
    @State private var detailID: Int?
    @State private var quick: Int?
    @State private var activeID: Int?
    @State private var notice: String?
    @State private var created: Int?
    @State private var duplicate: Int?
    @State private var pendingFilter: String?

    var body: some View {
        List {
            if !filterTitle.isEmpty {
                HStack {
                    Text(filterTitle).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    Button("重置") { query = LifeQuery(filter: query.filter) }.buttonStyle(.borderless)
                }
            }
            if page.rows.isEmpty && !page.loading && page.error == nil {
                if query.filter == "favorites" {
                    ContentUnavailableView {
                        Label(filterTitle.isEmpty ? "还没有收藏" : "没有符合条件的收藏", systemImage: "heart")
                    } description: {
                        Text(filterTitle.isEmpty ? "在列表或档案详情里轻点「收藏」，下次就能在这里找到它。" : "请尝试其他关键词或重置筛选。")
                    } actions: {
                        Button("浏览全部档案") { query = LifeQuery() }.buttonStyle(.borderedProminent)
                    }
                } else {
                    ContentUnavailableView {
                        Label(query == LifeQuery() ? "还没有档案" : "没有符合条件的档案", systemImage: "mappin.and.ellipse")
                    } description: {
                        Text("为常去的档口、小店或景点建一份档案，分享你的体验。")
                    } actions: {
                        Button("创建档案") { create() }.buttonStyle(.borderedProminent)
                    }
                }
            }
            ForEach(page.rows) { place in row(place) }
            LifeFooter(page: page) { next in await reload(next: next) }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 6) {
                scope("all", "全部", "square.grid.2x2")
                scope("favorites", "我的收藏", "heart.fill")
                scope("mine", "我评过", "star")
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.bar)
        }
        .navigationTitle("生活点评")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query.keyword, prompt: "搜索名称、地址或评论")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("创建档案", systemImage: "plus") { create() }
                options
            }
        }
        .task(id: session.storageAccount + "|" + query.path) {
            if !session.signedIn && (query.filter != "all" || query.sort == .unrated) {
                query.filter = "all"
                query.sort = .standard
                return
            }
            await reload(debounce: !query.keyword.isEmpty)
        }
        .refreshable { await reload() }
        .onChange(of: session.storageAccount) { _, _ in
            quick = nil
            if case .editor = sheet { sheet = nil }
        }
        .navigationDestination(item: $detailID) { id in
            LifeDetail(id: id).onDisappear { Task { await reload(keep: true) } }
        }
        .sheet(item: $sheet, onDismiss: {
            if let pendingFilter {
                if session.signedIn { query.filter = pendingFilter }
                self.pendingFilter = nil
            }
            if let id = created { created = nil; detailID = id }
        }) { value in
            switch value {
            case .account: LifeAccount()
            case .editor(let mode):
                LifeEditor(mode) { result in
                    if mode.placeMode {
                        let existing = Int(result.text("existing_id"))
                        let id = existing ?? LifeRecord(result.object("place"))?.id ?? Int(result.text("id"))
                        if let existing { duplicate = existing; notice = "该位置已有同名档案，没有重复创建。" }
                        else if result.text("warning") == "same_name_other_location" {
                            let locations = result.rows("similar").map { $0.text("location") }.joined(separator: "、")
                            notice = "已建档。另有同名档案，请核对位置：" + locations
                        } else { created = id }
                        query = LifeQuery()
                    }
                    quick = nil
                    Task { await reload(keep: true) }
                }
            }
        }
        .alert("生活点评", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            if let duplicate { Button("查看现有档案") { detailID = duplicate; self.duplicate = nil } }
            Button("好") { duplicate = nil }
        } message: { Text(notice ?? "") }
    }

    private var filterTitle: String {
        var items = [query.category, LifeAPI.fixedZone(query.category) == nil ? LifeAPI.zoneLabel(query.zone) : ""]
        if query.sort != .standard { items.append(query.sort.label) }
        if !query.keyword.isEmpty { items.append("搜索结果") }
        return items.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var options: some View {
        Menu {
            Picker("分类", selection: $query.category) {
                Text("全部分类").tag("")
                ForEach(LifeAPI.categories, id: \.self) { Text($0).tag($0) }
            }
            if LifeAPI.fixedZone(query.category) == nil {
                Picker("范围", selection: $query.zone) {
                    Text("全部范围").tag("")
                    Text("校内").tag("校内")
                    Text(LifeAPI.zoneLabel("周边")).tag("周边")
                }
            }
            Picker("排序", selection: $query.sort) {
                ForEach(LifeSort.allCases, id: \.self) { sort in
                    if sort != .unrated || session.signedIn { Text(sort.label).tag(sort) }
                }
            }
            Section {
                Button("显示全部") { query = LifeQuery() }
                Button("社区账号", systemImage: "person.crop.circle") { sheet = .account }
            }
        } label: { Label("筛选和排序", systemImage: "ellipsis.circle") }
    }

    @ViewBuilder private func row(_ place: LifeRecord) -> some View {
        let fields = place.fields
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if let cover = place.cover { LifePhoto(item: cover, edge: 54) }
                Button { detailID = place.id } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(place.title).font(.headline)
                            Text(fields.text("location")).font(.subheadline).foregroundStyle(.secondary)
                            Text(fields.text("category") + " · \(fields.countValue("count")) 人评分")
                                .font(.caption).foregroundStyle(.secondary)
                        }.multilineTextAlignment(.leading)
                        Spacer()
                        if fields.countValue("count") > 0 {
                            Label(LifeAPI.summary(fields), systemImage: "star.fill")
                                .foregroundStyle(.orange).font(.subheadline.bold())
                        }
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            HStack {
                Text(place.score == 0 ? "轻点评分" : "我的评分").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                LifeStars(score: place.score) { score in
                    run(place.id) {
                        if score != place.score {
                            _ = try await session.request("/api/life/reviews","POST",["place_id":place.id,"rating":score])
                        }
                        quick = place.id
                    }
                }
            }
            if let review = place.top {
                Button { detailID = place.id } label: {
                    (Text("热评  ").foregroundColor(.orange).bold() + Text(review.text.isEmpty ? "图片点评" : review.text))
                        .font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
                LifePhotos(images: review.images)
            }
            HStack {
                if let review = place.top {
                    Button {
                        run(place.id) { try await session.likeLife(review) }
                    } label: {
                        Label(review.fields.text("likes"), systemImage: review.fields.flag("liked") ? "hand.thumbsup.fill" : "hand.thumbsup")
                    }
                } else {
                    Button("写第一条评论") { compose(place) }.font(.subheadline)
                }
                Spacer()
                if activeID == place.id { ProgressView() }
                LifeFavoriteButton(selected: fields.flag("favorited")) {
                    run(place.id) { try await session.favoriteLife(place) }
                }
            }.buttonStyle(.borderless)
            if quick == place.id {
                Button { compose(place) } label: {
                    HStack {
                        CommunityAvatar(row: session.user, size: 30)
                        Text(place.score == 5 ? "给了五星，说说最喜欢哪一点吧！" : "补充评论或添加图片")
                            .font(.subheadline).multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "photo.badge.plus")
                    }.padding(9).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
            }
        }.padding(.vertical, 4).disabled(activeID != nil)
    }

    private func create() {
        sheet = session.signedIn ? .editor(.place(nil, query.category)) : .account
    }
    private func scope(_ value: String, _ label: String, _ icon: String) -> some View {
        let selected = query.filter == value
        let tint = value == "favorites" ? Color.pink : Color.accentColor
        return Button {
            if value != "all" && !session.signedIn {
                pendingFilter = value
                sheet = .account
            } else { query.filter = value }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(label).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(selected ? .white : tint)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(selected ? tint : tint.opacity(0.1), in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func reload(next: Bool = false, debounce: Bool = false, keep: Bool = false) async {
        await page.load(session, path: query.path, key: "places", next: next, debounce: debounce,
                        minimum: keep ? max(page.rows.count, 20) : 20)
    }
    private func compose(_ place: LifeRecord) {
        run(place.id, refresh: false) {
            let detail = try await session.request("/api/life/places/\(place.id)")
            sheet = .editor(.review(place.id, LifeRecord(detail.object("my_review")), place.score))
        }
    }
    private func run(_ id: Int, refresh: Bool = true, action: @escaping () async throws -> Void) {
        guard session.signedIn else { sheet = .account; return }
        guard activeID == nil else { return }
        activeID = id
        Task {
            defer { activeID = nil }
            do {
                try await action()
                if refresh { await reload(keep: true) }
            } catch { if !(error is CancellationError) { notice = error.toolboxMessage } }
        }
    }
}

extension CommunitySession {
    func likeLife(_ review: LifeRecord) async throws {
        guard signedIn, review.canLike else { throw AssessmentFailure.message("仅文字或图片点评支持点赞。") }
        _ = try await request("/api/life/reviews/\(review.id)/like", "PUT", ["liked": !review.fields.flag("liked")])
    }
    func favoriteLife(_ place: LifeRecord) async throws {
        guard signedIn else { throw AssessmentFailure.message("请先登录社区账号。") }
        _ = try await request("/api/life/places/\(place.id)/favorite", "PUT", ["favorited": !place.fields.flag("favorited")])
    }
}
