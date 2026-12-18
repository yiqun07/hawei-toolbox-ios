import SwiftUI

extension Dictionary where Key == String, Value == Any {
    func flag(_ key: String) -> Bool { ["1", "true", "yes"].contains(text(key).lowercased()) }
    func countValue(_ key: String) -> Int { Swift.max(0, Int(text(key)) ?? 0) }
}

struct CommunityIdea: Identifiable {
    struct Option: Identifiable {
        let id: String
        let label: String
        let count: Int
        var payload: RainJSON {
            if let key = Int64(id) { return ["option_id": key] }
            return ["choice": id]
        }
    }
    let id: Int64
    let title: String
    let options: [Option]
    let images: [String]
    let open: Bool
    let selection: String
    let visible: Bool
    let total: Int
    var canVote: Bool { open && selection.isEmpty && options.count >= 2 }

    init?(_ row: RainJSON) {
        guard let key = Int64(row.text("id")), key > 0 else { return nil }
        id = key
        title = row.text("title")
        images = CommunityImages.keys(row)
        open = ["open", ""].contains(row.text("status"))
        var choices = row.rows("options").compactMap { value -> Option? in
            guard let key = Int64(value.text("id")), key > 0, !value.text("label").isEmpty else { return nil }
            return Option(id: String(key), label: value.text("label"), count: value.countValue("count"))
        }
        if choices.isEmpty {
            choices = ["a","b"].compactMap { name in
                guard !row.text(name).isEmpty else { return nil }
                return Option(id: name, label: row.text(name), count: row.countValue(name + "_count"))
            }
        }
        options = choices
        let voted = row.text("voted").lowercased()
        if row.countValue("voted_option") > 0 { selection = row.text("voted_option") }
        else if voted == "a" || voted == "b" {
            selection = choices.dropFirst(voted == "a" ? 0 : 1).first?.id ?? voted
        } else { selection = ["0","false",""].contains(voted) ? "" : voted }
        visible = !open || !selection.isEmpty || row.flag("visible")
        total = max(row.countValue("total"), choices.reduce(0) { $0 + $1.count })
    }

    static func proposal(_ text: String, options: [String]) -> RainJSON? {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard (2...60).contains(title.utf16.count), (2...100).contains(labels.count),
              labels.allSatisfy({ (1...30).contains($0.utf16.count) }) else { return nil }
        return ["title": title, "options": labels, "a": labels[0], "b": labels[1]]
    }
}

struct IdeaPage: View {
    @EnvironmentObject private var session: CommunitySession
    @EnvironmentObject private var features: FeatureSettings
    var body: some View {
        Group {
            if session.signedIn { IdeaList().id(session.storageAccount) }
            else if features.disabled.contains(.community) { Text("请先在系统设置中开启社区账号。") }
            else { NativeCommunity() }
        }.navigationTitle("大家来投票").navigationBarTitleDisplayMode(.inline)
    }
}

private struct IdeaList: View {
    private struct Action: Identifiable {
        let id = UUID()
        let question: String
        let label: String
        let path: String
        var body: RainJSON?
    }
    @EnvironmentObject private var session: CommunitySession
    @State private var ideas: [CommunityIdea] = []
    @State private var manager: Bool?
    @State private var award: String?
    private var admin: Bool { session.canManage && manager != false }
    @State private var busy = false
    @State private var loading = true
    @State private var error: String?
    @State private var pending: Action?
    @State private var adding = false
    @State private var revision = UUID()
    var body: some View {
        List {
            Section {
                Text("每个想法只能投一票，确认后不能修改。投票后或截止后可以查看票数。")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let award { Label(award, systemImage: "checkmark.seal.fill").foregroundStyle(.green) }
                if admin {
                    Text("轻点结果查看该选项的投票人。").font(.caption)
                    Button("新想法", systemImage: "plus") { adding = true }
                }
            }
            if loading || busy { ProgressView() }
            if let error { Text(error); Button("重新加载") { Task { await load() } } }
            else if ideas.isEmpty && !loading { ContentUnavailableView("暂无投票", systemImage: "chart.bar") }
            ForEach(ideas) { idea in
                Section {
                    Text(idea.title).font(.headline)
                    ForEach(idea.images.indices,id:\.self) { n in
                        AdminPhoto(key:idea.images[n],source:.idea,title:"投票配图 \(n+1)").id(idea.images[n])
                    }
                    ForEach(idea.options) { option in
                        if admin {
                            NavigationLink { IdeaVoters(idea:idea, option:option) } label: { result(idea, option) }
                        } else if idea.visible { result(idea, option) }
                        if idea.canVote {
                            Button {
                                pending = Action(question: "投给「\(option.label)」？投出后无法修改。", label: "确认投票",
                                                 path: "/api/ideas/\(idea.id)/vote", body: option.payload)
                            } label: {
                                HStack { Text(option.label); Spacer(); Image(systemName: "circle") }
                            }
                        }
                    }
                    if idea.visible || admin { Text("共 \(idea.total) 票").font(.footnote).foregroundStyle(.secondary) }
                    if admin {
                        if idea.open {
                            Button("截止投票") {
                                pending = Action(question: "截止「\(idea.title)」并公开结果？", label: "截止",
                                                 path: "/api/ideas/\(idea.id)/close", body: [:])
                            }
                        }
                        Button("删除投票", role: .destructive) {
                            pending = Action(question: "永久删除「\(idea.title)」和所有投票记录？", label: "删除",
                                             path: "/api/ideas/\(idea.id)")
                        }
                    }
                } header: {
                    Text(!idea.open ? "已截止" : idea.selection.isEmpty ? "进行中" : "已投票")
                }
            }
        }
        .disabled(busy)
        .task { await load() }
        .refreshable { await load() }
        .alert(pending?.question ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { action in
            Button(action.label, role: action.body == nil ? .destructive : nil) { perform(action) }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $adding) {
            NewIdea { payload in
                guard admin else { throw AssessmentFailure.message("当前账号没有投票管理权限。") }
                _ = try await session.request("/api/ideas", "POST", payload)
                await load()
            }
        }
    }

    private func result(_ idea: CommunityIdea, _ option: CommunityIdea.Option) -> some View {
        let ratio = Double(option.count) / Double(max(1, idea.total))
        return VStack(alignment: .leading) {
            HStack {
                if idea.selection == option.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).accessibilityLabel("我的选择") }
                Text(option.label)
                Spacer()
                Text("\(option.count) 票 · " + ratio.formatted(.percent.precision(.fractionLength(0)))).font(.footnote).monospacedDigit()
            }
            ProgressView(value: ratio)
        }
    }

    private func perform(_ action: Action) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                award = nil
                let result = try await session.request(action.path, action.body == nil ? "DELETE" : "POST", action.body)
                if action.path.hasSuffix("/vote"), result.countValue("contribution_point") > 0 {
                    award = "投票成功，贡献值 +" + result.text("contribution_point")
                }
                ideas = []
                await load()
            } catch { self.error = error.toolboxMessage }
        }
    }

    private func load() async {
        let key = UUID()
        revision = key
        loading = true
        defer { if revision == key { loading = false } }
        do {
            let result = try await session.request("/api/ideas")
            guard revision == key, !Task.isCancelled else { return }
            ideas = result.rows("ideas").compactMap(CommunityIdea.init)
            manager = result["can_manage"] == nil ? nil : result.flag("can_manage")
            session.openVotes = ideas.filter(\.canVote).count
            error = nil
        } catch { if revision == key && !Task.isCancelled { self.error = error.toolboxMessage } }
    }
}

private struct NewIdea: View {
    let send: (RainJSON) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var subject = ""
    @State private var images: [Data] = []
    @State private var processing = false
    @State private var options = ["", ""]
    @State private var busy = false
    @State private var error: String?
    private var payload: RainJSON? { CommunityIdea.proposal(subject, options: options) }
    var body: some View {
        NavigationStack {
            Form {
                TextField("标题（2～60 字）", text: $subject, axis: .vertical)
                FeedbackPhotos(images:$images,processing:$processing,imageOnlyAllowed:false)
                Section("选项（每项最多 30 字）") {
                    ForEach(options.indices, id: \.self) { n in
                        HStack {
                            TextField("选项 \(n + 1)", text: Binding(get: { options.indices.contains(n) ? options[n] : "" },
                                                                  set: { if options.indices.contains(n) { options[n] = $0 } }))
                            Button("移除选项", systemImage: "minus.circle") { options.remove(at: n) }
                                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(options.count <= 2)
                        }
                    }
                    Button("添加选项（\(options.count)/100）") { options.append("") }.disabled(options.count >= 100)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("新想法")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发布") {
                        guard var payload, !busy, !processing else { return }
                        do { try CommunityImages.add(images,to:&payload) } catch { self.error = error.toolboxMessage; return }
                        busy = true
                        Task {
                            defer { busy = false }
                            do { try await send(payload); dismiss() } catch { self.error = error.toolboxMessage }
                        }
                    }.disabled(payload == nil || processing)
                }
            }.disabled(busy).interactiveDismissDisabled(busy)
        }
    }
}

private struct IdeaVoters: View {
    let idea: CommunityIdea
    let option: CommunityIdea.Option
    @EnvironmentObject private var session: CommunitySession
    @State private var voters: [RainJSON]?
    @State private var error: String?
    var body: some View {
        List {
            if !session.canManage { Text("当前账号无权查看名单。") }
            else if let error { Text(error) }
            else if let voters {
                Section("\(option.label) · \(voters.count) 人") {
                    if voters.isEmpty { Text("还没有人投这个选项") }
                    ForEach(voters.indices,id:\.self) { index in
                        let row = voters[index]
                        HStack {
                            CommunityAvatar(row:row,size:36)
                            Text(row.text("nickname"))
                            if let number = CommunitySession.number(for:row) {
                                Text(number).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            } else { ProgressView() }
        }.navigationTitle("投票人")
        .task(id:session.storageAccount) {
            voters = nil; error = nil
            guard session.canManage else { return }
            do {
                let result = try await session.request("/api/staff/ideas/\(idea.id)/voters")
                guard session.canManage, !Task.isCancelled else { return }
                guard let row = result.rows("options").first(where:{ $0.text("id") == option.id }),
                      let items = row["voters"] as? [RainJSON] else { throw RainError.response }
                voters = items
            } catch { if !Task.isCancelled { self.error = error.toolboxMessage } }
        }
    }
}
