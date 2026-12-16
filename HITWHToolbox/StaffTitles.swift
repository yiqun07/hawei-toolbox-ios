import SwiftUI

struct StaffTitleDraft: Identifiable {
    static let colors = [
        ("绿", "#38A169", "#2C7A7B"), ("蓝", "#2B6CB0", "#1A4E86"),
        ("紫", "#6B46C1", "#B83280"), ("金", "#D69E2E", "#DD6B20"),
        ("红", "#C53030", "#742A2A")
    ]
    let id: Int
    let original: RainJSON
    var name: String
    var icon: String
    var detail: String
    var mode: String
    var board: String
    var lower: Int
    var upper: Int
    var active: Bool
    var custom: Bool
    var recipient: String
    var color: Int

    init(_ row: RainJSON = [:]) {
        original = row
        id = row.countValue("id")
        name = row.text("name")
        icon = row.text("icon")
        detail = row.text("description")
        mode = id == 0 ? "redeem" : row.text("mode")
        board = row.text("board") == "month" ? "month" : "total"
        lower = min(10, max(1, row.countValue("rank_min")))
        upper = min(10, max(lower, row.countValue("rank_max")))
        active = row.text("status") != "disabled"
        custom = row.countValue("owner_id") > 0
        recipient = custom ? row.text("owner_seq") : ""
        color = Self.colors.firstIndex { $0.1 == row.text("color_from").uppercased() && $0.2 == row.text("color_to").uppercased() } ?? (row.text("color_from").isEmpty ? 1 : -1)
    }
    var personal: Bool { mode == "exclusive" && custom }
    var deletable: Bool { id > 0 && (personal || original.countValue("owners") == 0) }
    var sequence: Int? {
        let trimmed = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed)
    }
    var validation: String? {
        if !(1...8).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count) { return "称号名称需填 1～8 个字。" }
        if icon.unicodeScalars.count > 8 || detail.unicodeScalars.count > 60 { return "图标最多 8 个字符，说明最多 60 个字。" }
        if [name,icon,detail].contains(where: { $0.rangeOfCharacter(from: CharacterSet(charactersIn: "<>\r\n")) != nil }) { return "请去掉尖括号和换行符。" }
        if mode == "rank" && (!(1...10).contains(lower) || !(1...10).contains(upper) || upper < lower) { return "名次范围应在第 1～10 名内，起始名次不能大于结束名次。" }
        if id > 0 && (original.countValue("owner_id") > 0) != personal { return "已有称号不能变更定制类型。" }
        if id == 0 && personal && (sequence ?? 0) <= 0 { return "请填写收件人的社区编号。" }
        return nil
    }
    var payload: RainJSON {
        var body: RainJSON = ["name":name.trimmingCharacters(in: .whitespacesAndNewlines),
                              "description":detail,"icon":icon,"mode":mode,"personal":personal,
                              "status":active ? "active" : "disabled"]
        if id > 0 { body["id"] = id }
        if Self.colors.indices.contains(color) {
            body["color_from"] = Self.colors[color].1
            body["color_to"] = Self.colors[color].2
        } else {
            body["color_from"] = original.text("color_from")
            body["color_to"] = original.text("color_to")
        }
        if mode == "rank" {
            body["board"] = board
            body["rank_min"] = lower
            body["rank_max"] = upper
        }
        if id == 0 && personal, let sequence { body["owner_seq"] = sequence }
        return body
    }
}

struct StaffTitles: View {
    @EnvironmentObject private var session: CommunitySession
    @State private var rows: [CommunityTitle] = []
    @State private var stats: RainJSON = [:]
    @State private var draft: StaffTitleDraft?
    @State private var keyword = ""
    @State private var loading = true
    @State private var error: String?
    @State private var revision = UUID()
    private var visible: [CommunityTitle] {
        rows.filter { keyword.isEmpty || $0.name.localizedStandardContains(keyword) || $0.row.text("owner_nickname").localizedStandardContains(keyword) }
    }
    var body: some View {
        List {
            if session.canManage {
                if !stats.isEmpty {
                    Section {
                        HStack {
                            metric("全部", "total")
                            metric("启用", "active")
                            metric("停用", "disabled")
                            metric("定制", "custom")
                        }
                    }
                }
                if loading { ProgressView() }
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("重试") { Task { await load() } }
                } else if !loading && visible.isEmpty { Text("暂无匹配称号").foregroundStyle(.secondary) }
                ForEach(visible) { item in
                    Button {
                        draft = StaffTitleDraft(item.row)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 6) {
                                TitleChip(row: item.row)
                                Text(item.method).font(.caption).foregroundStyle(.secondary)
                                if item.row.countValue("owner_id") > 0 {
                                    Text(item.row.text("owner_nickname") + " #" + item.row.text("owner_seq")).font(.caption)
                                }
                            }
                            Spacer()
                            VStack(alignment: .trailing) {
                                Text(item.active ? "已启用" : "已停用")
                                Text(item.row.text("owners") + " 人拥有").foregroundStyle(.secondary)
                            }.font(.footnote)
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            } else { Text("仅管理员和运营管理员可以管理称号。") }
        }
        .navigationTitle("称号管理").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $keyword, prompt: "称号或收件人")
        .toolbar {
            if session.canManage { Button("新建称号", systemImage: "plus") { draft = StaffTitleDraft() } }
        }
        .sheet(item: $draft) { initial in
            StaffTitleEditor(value: initial) { body in
                guard session.canManage else { throw AssessmentFailure.message("管理权限已变更。") }
                _ = try await session.request("/api/staff/title", "POST", body)
                draft = nil
                await load()
                try? await session.refresh()
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }
    private func metric(_ label: String, _ key: String) -> some View {
        VStack {
            Text(stats.text(key)).font(.title3.bold().monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }
    private func load() async {
        guard session.canManage else { rows = []; return }
        let id = UUID()
        revision = id
        loading = true
        defer { if id == revision { loading = false } }
        do {
            let result = try await session.request("/api/staff/titles")
            guard id == revision, session.canManage, !Task.isCancelled else { return }
            guard let data = result["titles"] as? [RainJSON] else { throw RainError.response }
            stats = result.object("stats")
            rows = data.map(CommunityTitle.init).filter { $0.id > 0 }
            error = nil
        } catch { if revision == id && !Task.isCancelled { self.error = error.toolboxMessage } }
    }
}

private struct StaffTitleEditor: View {
    @State var value: StaffTitleDraft
    let save: (RainJSON) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var confirmDelete = false
    @State private var confirmSave = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !value.name.isEmpty { TitleChip(row: value.payload) }
                    TextField("名称（1～8 个字）", text: $value.name)
                    TextField("图标或表情（可选）", text: $value.icon)
                    TextField("说明（最多 60 字）", text: $value.detail)
                    Picker("配色", selection: $value.color) {
                        if value.color < 0 { Text("保留原色").tag(-1) }
                        ForEach(StaffTitleDraft.colors.indices, id: \.self) { i in
                            Text(StaffTitleDraft.colors[i].0).tag(i)
                        }
                    }
                    Toggle("启用称号", isOn: $value.active)
                }
                method
                if let reason = value.validation { Text(reason).foregroundStyle(.secondary).font(.footnote) }
                if let error { Text(error).foregroundStyle(.red) }
                if busy { ProgressView() }
                if value.id > 0 {
                    Section {
                        Button("删除称号", role: .destructive) { confirmDelete = true }.disabled(!value.deletable)
                    } footer: {
                        if !value.deletable { Text("仍有用户拥有，暂不能删除。可关闭「启用称号」并保存。") }
                    }
                }
            }
            .navigationTitle(value.id == 0 ? "新增称号" : "编辑称号").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if (value.personal && value.id == 0) || !value.active { confirmSave = true }
                        else { submit(value.payload) }
                    }.disabled(value.validation != nil)
                }
            }
            .confirmationDialog("删除「\(value.original.text("name"))」？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("永久删除", role: .destructive) { submit(["id":value.id,"action":"delete"]) }
            } message: { Text(value.personal ? "此操作也会移除收件人的拥有与佩戴记录，无法撤销。" : "删除后无法撤销。") }
            .alert("确认保存？", isPresented: $confirmSave) {
                Button("确认保存") { submit(value.payload) }
                Button("取消", role: .cancel) {}
            } message: {
                Text(value.personal && value.id == 0 ? "将为社区编号 #\(value.sequence ?? 0) 创建并发放「\(value.name)」。创建后无法更换收件人。" : "将停用「\(value.name)」，其他用户无法再兑换。")
            }
            .disabled(busy).interactiveDismissDisabled(busy)
        }
    }

    @ViewBuilder private var method: some View {
        Section("获取方式") {
            Picker("类型", selection: $value.mode) {
                Text("兑换券").tag("redeem")
                Text("专属").tag("exclusive")
                Text("贡献榜").tag("rank")
            }.pickerStyle(.segmented).disabled(value.id > 0 && value.custom)
            if value.mode == "rank" {
                Picker("榜单", selection: $value.board) {
                    Text("总榜").tag("total")
                    Text("月榜").tag("month")
                }
                Stepper("从第 \(value.lower) 名", value: $value.lower, in: 1...10)
                Stepper("至第 \(value.upper) 名", value: $value.upper, in: 1...10)
            }
            if value.mode == "exclusive" {
                Toggle("个人定制", isOn: $value.custom).disabled(value.id != 0)
                if value.personal {
                    if value.id == 0 {
                        TextField("收件人社区编号", text: $value.recipient).keyboardType(.numberPad)
                    } else {
                        LabeledContent("固定收件人", value: value.original.text("owner_nickname") + " #" + value.recipient)
                    }
                }
            }
        }
    }
    private func submit(_ payload: RainJSON) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await save(payload) }
            catch { self.error = error.toolboxMessage }
        }
    }
}

