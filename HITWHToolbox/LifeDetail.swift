import SwiftUI

struct LifeDetail: View {
    let id: Int
    @EnvironmentObject private var session: CommunitySession
    @Environment(\.dismiss) private var dismiss
    @StateObject private var comments = LifePage()
    @State private var detail: RainJSON = [:]
    @State private var loading = false
    @State private var working = false
    @State private var failure: String?
    @State private var message: String?
    @State private var deletingPlace: Bool?
    @State private var sheet: LifeSheet?
    @State private var revision = UUID()
    private var path: String { "/api/life/places/\(id)" }
    private var place: LifeRecord? { LifeRecord(detail.object("place")) }
    private var own: LifeRecord? { LifeRecord(detail.object("my_review")) }
    private var photos: [LifeRecord] {
        if detail["images"] != nil { return detail.rows("images").compactMap(LifeRecord.init) }
        return place?.images ?? []
    }

    var body: some View {
        List {
            if let failure {
                Text(failure).foregroundStyle(.secondary)
                Button("重试") { Task { await reload() } }
            }
            if loading || working { ProgressView() }
            if let place {
                Section {
                    Text(place.title).font(.title3.bold())
                    Label(place.fields.text("location"), systemImage: "mappin.and.ellipse").foregroundStyle(.secondary)
                    HStack {
                        Text(place.fields.text("category"))
                        Spacer()
                        Text("\(place.fields.countValue("count")) 人评分").foregroundStyle(.secondary)
                        Label(LifeAPI.summary(place.fields), systemImage: "star.fill").foregroundStyle(.orange)
                    }.font(.subheadline)
                    LifePhotos(images: photos)
                    LifeFavoriteButton(selected: place.fields.flag("favorited")) {
                        perform { try await session.favoriteLife(place) }
                    }
                }
                Section("我的点评") {
                    if let own { reviewContent(own, personal: true) }
                    Button(own == nil ? "写点评" : "修改评分、评论和图片", systemImage: "square.and.pencil") {
                        edit(.review(id, own, place.score))
                    }
                    if own != nil { Button("删除我的点评", role: .destructive) { deletingPlace = false } }
                }
                Section("大家的点评") {
                    let visible = comments.rows.filter { $0.id != own?.id }
                    if visible.isEmpty && !comments.loading && comments.error == nil && !comments.more {
                        Text("还没有其他点评").foregroundStyle(.secondary)
                    }
                    ForEach(visible) { review in reviewContent(review, personal: false) }
                    LifeFooter(page: comments) { next in await loadReviews(next) }
                }
            }
        }
        .disabled(working)
        .navigationTitle("档案详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let place {
                Menu {
                    if detail.flag("can_edit") {
                        Button("编辑档案") {
                            var fields = place.fields
                            fields["images"] = photos.map(\.fields)
                            edit(.place(LifeRecord(fields), ""))
                        }
                    }
                    Button("举报档案") { edit(.report("place", id)) }
                    if detail.flag("can_delete") {
                        Button("删除档案", role: .destructive) { deletingPlace = true }
                    }
                } label: { Label("档案操作", systemImage: "ellipsis.circle") }
            }
        }
        .task(id: session.storageAccount) { detail = [:]; await reload() }
        .refreshable { await reload() }
        .sheet(item: $sheet) { item in
            switch item {
            case .account: LifeAccount()
            case .editor(let mode):
                LifeEditor(mode) { _ in
                    if mode.reporting { message = "举报已提交。" }
                    else { Task { await reload() } }
                }
            }
        }
        .confirmationDialog(deletingPlace == true ? "确认删除这份档案及关联内容？" : "确认删除自己的评分和配图？",
            isPresented: Binding(get: { deletingPlace != nil }, set: { if !$0 { deletingPlace = nil } }),
            titleVisibility: .visible, presenting: deletingPlace) { archive in
                Button("删除", role: .destructive) {
                    perform(refresh: !archive) {
                        if archive {
                            guard detail.flag("can_delete") else { throw RainError.response }
                            _ = try await session.request(path, "DELETE")
                            dismiss()
                        } else if let own {
                            _ = try await session.request("/api/life/reviews/\(own.id)", "DELETE")
                        }
                    }
                }
            }
        .alert("生活点评", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") {}
        } message: { Text(message ?? "") }
    }

    private func reviewContent(_ review: LifeRecord, personal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if !personal {
                    Text(review.fields.text("nickname")).font(.headline)
                    if !review.fields.text("seq").isEmpty {
                        Text("#" + review.fields.text("seq")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Label(review.fields.text("rating"), systemImage: "star.fill").foregroundStyle(.orange)
            }
            if !review.text.isEmpty { Text(review.text).textSelection(.enabled) }
            LifePhotos(images: review.images)
            HStack {
                if let date = review.fields.timestamp("updated_at") { Text(date, style: .date).foregroundStyle(.secondary) }
                Spacer()
                if review.canLike {
                    Button { perform { try await session.likeLife(review) } } label: {
                        Label(review.fields.text("likes"), systemImage: review.fields.flag("liked") ? "hand.thumbsup.fill" : "hand.thumbsup")
                    }
                }
                if !personal { Button("举报") { edit(.report("review", review.id)) } }
            }.font(.footnote).buttonStyle(.borderless)
        }.padding(.vertical, 3)
    }

    private func edit(_ mode: LifeEdit) {
        sheet = session.signedIn ? .editor(mode) : .account
    }
    private func perform(refresh: Bool = true, _ action: @escaping () async throws -> Void) {
        guard session.signedIn else { sheet = .account; return }
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try await action()
                if refresh { await reload() }
            } catch { if !(error is CancellationError) { message = error.toolboxMessage } }
        }
    }
    private func reload() async {
        let request = UUID()
        revision = request
        loading = true
        failure = nil
        defer { if request == revision { loading = false } }
        do {
            let result = try await session.request(path)
            guard !Task.isCancelled, revision == request else { return }
            guard LifeRecord(result.object("place"))?.id == id else { throw RainError.response }
            detail = result
            await loadReviews(false)
        } catch {
            if !Task.isCancelled && revision == request {
                detail = [:]
                failure = error.toolboxMessage
            }
        }
    }
    private func loadReviews(_ next: Bool) async {
        await comments.load(session, path: path + "/reviews", key: "reviews", next: next, minimum: max(20, comments.rows.count))
    }
}
