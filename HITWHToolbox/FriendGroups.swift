import SwiftUI
import PhotosUI

struct GroupForm {
    var id: Int?
    var name: String
    var number: String
    var description: String
    var sort: String
    var visible: Bool
    var qr: Data?
    var clearQR = false

    init(_ row: RainJSON) {
        id = Int(row.text("id"))
        name = row.text("name")
        number = row.text("group_no")
        description = row.text("description")
        sort = row.text("sort")
        visible = row.text("status") != "hidden"
    }
    func payload(includeManagement: Bool = true) throws -> RainJSON {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...30).contains(title.utf16.count), (1...40).contains(group.utf16.count),
              !group.contains(where: \.isWhitespace), description.utf16.count <= 1000 else {
            throw AssessmentFailure.message("请检查群名、群号和说明长度。群号不能包含空格。")
        }
        var body: RainJSON = ["name": title, "group_no": group, "description": description]
        if includeManagement { body["status"] = visible ? "active" : "hidden" }
        if let id { body["id"] = id }
        if includeManagement && !sort.isEmpty {
            guard let order = Int(sort), (-99999...99999).contains(order) else {
                throw AssessmentFailure.message("排序请输入 −99999 至 99999 之间的整数。")
            }
            body["sort"] = order
        }
        if let qr { body["qr_data"] = "data:image/jpeg;base64," + qr.base64EncodedString() }
        else if clearQR { body["qr_clear"] = true }
        return body
    }
}

struct FriendGroups: View {
    @EnvironmentObject private var session: CommunitySession
    @State private var groups: [LifeRecord] = []
    @State private var search = ""
    @State private var busy = false
    @State private var errorText = ""
    @State private var manage = false
    @State private var adding = false
    @State private var editing: LifeRecord?
    @State private var deleting: LifeRecord?
    @State private var refresh = 0
    @State private var requestID = UUID()

    private var filtered: [LifeRecord] {
        groups.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) ||
            $0.fields.text("group_no").contains(search) }
    }
    var body: some View {
        List {
            if session.admin { Toggle("管理友群", isOn: $manage).disabled(busy) }
            if session.canManage { Button("添加友群", systemImage: "plus") { adding = true } }
            if busy { ProgressView() }
            if !errorText.isEmpty {
                Text(errorText).foregroundStyle(.secondary)
                Button("重试") { refresh += 1 }
            }
            if filtered.isEmpty && !busy && errorText.isEmpty {
                ContentUnavailableView("暂无匹配的群", systemImage: "bubble.left.and.bubble.right")
            }
            Section {
                ForEach(filtered) { item in
                    if manage && session.admin {
                        VStack(alignment: .leading, spacing: 9) {
                            groupLabel(item)
                            HStack {
                                Text(item.fields.text("status") == "hidden" ? "已隐藏" : "显示中")
                                Text("排序 " + item.fields.text("sort")).foregroundStyle(.secondary)
                                Spacer()
                                Button("编辑") { editing = item }
                                Button("删除", role: .destructive) { deleting = item }
                            }.buttonStyle(.borderless).font(.subheadline)
                        }
                    } else {
                        NavigationLink { GroupDetail(group: item) { refresh += 1 } } label: { groupLabel(item) }
                    }
                }
            } header: { Text("共 \(filtered.count) 个群") }
            footer: { Text("信息由管理员整理。请核对群号和群规，谨防广告与诈骗。") }
        }
        .searchable(text: $search, prompt: "搜索群名称或群号")
        .navigationTitle("友群广场")
        .task(id: "\(manage)-\(refresh)") { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding) { GroupEditor(row: [:]) { refresh += 1 } }
        .sheet(item: $editing) { item in GroupEditor(row: item.fields) { refresh += 1 } }
        .confirmationDialog("确认删除「\(deleting?.title ?? "")」？删除后无法恢复。",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { group in
            Button("删除友群", role: .destructive) {
                guard session.admin, manage, !busy else { return }
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        _ = try await session.request("/api/admin/friend-groups/action", "POST", ["id": group.id, "action":"delete"])
                        groups.removeAll { $0.id == group.id }
                    } catch { errorText = error.toolboxMessage }
                }
            }
        }
    }
    private func groupLabel(_ item: LifeRecord) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "person.2.fill").foregroundStyle(.blue).frame(width: 42, height: 42)
                .background(.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.headline)
                Text(item.fields.text("group_no")).monospacedDigit().font(.subheadline).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 3)
    }
    private func load() async {
        let nonce = UUID()
        requestID = nonce
        busy = true
        errorText = ""
        groups = []
        defer { if nonce == requestID { busy = false } }
        let admin = manage && session.admin
        do {
            let data = try await session.request(admin ? "/api/admin/friend-groups/list?status=all" : "/api/friend-groups")
            guard nonce == requestID, admin == (manage && session.admin) else { return }
            groups = data.rows("groups").compactMap(LifeRecord.init)
        } catch { if nonce == requestID && !Task.isCancelled { errorText = error.toolboxMessage } }
    }
}

private struct GroupDetail: View {
    let group: LifeRecord
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var deleting = false
    @State private var busy = false
    @EnvironmentObject private var session: CommunitySession
    @State private var data: RainJSON = [:]
    @State private var enlarged = false
    @State private var copied = false
    @State private var failure = ""
    var body: some View {
        List {
            Section {
                Text(group.title).font(.title2.bold())
                let number = data.text("group_no").isEmpty ? group.fields.text("group_no") : data.text("group_no")
                Text(number).monospacedDigit().textSelection(.enabled)
                Button(copied ? "已复制群号" : "复制群号", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = number
                    copied = true
                }
            }
            if !failure.isEmpty {
                Text(failure)
                Button("重试") { Task { await load() } }
            } else if data.isEmpty { ProgressView() }
            else {
                if session.canManage {
                    Section("管理友群") {
                        Button("修改群信息") { editing = true }
                        Button("删除友群", role: .destructive) { deleting = true }
                    }.disabled(busy)
                }
                Section("功能说明") { Text(data.text("description").isEmpty ? "暂无功能说明" : data.text("description")).textSelection(.enabled) }
                Section("群二维码") {
                    if let url = CommunityHost.photo(data.text("qr_url")) {
                        AsyncImage(url: url) { phase in
                            if let image = phase.image {
                                Button { enlarged = true } label: {
                                    image.resizable().interpolation(.none).scaledToFit().frame(maxWidth: 290)
                                }.buttonStyle(.plain)
                                .sheet(isPresented: $enlarged) {
                                    NavigationStack {
                                        image.resizable().interpolation(.none).scaledToFit().padding()
                                            .toolbar {
                                                ToolbarItem(placement: .cancellationAction) { Button("关闭") { enlarged = false } }
                                                ToolbarItem(placement: .primaryAction) {
                                                    ShareLink(item: image, preview: SharePreview("群二维码", image: image))
                                                }
                                            }
                                    }
                                }
                            } else if phase.error != nil { Text("二维码暂时无法加载，请复制群号查找。") }
                            else { ProgressView() }
                        }
                    } else { Text("暂无二维码，请复制群号后在 QQ 或微信中查找。").foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle("群详情").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editing) {
            GroupEditor(row: data, basic: true) { dismiss(); changed() }
        }
        .confirmationDialog("确认删除「\(group.title)」？删除后无法恢复。", isPresented: $deleting, titleVisibility: .visible) {
            Button("确认删除", role: .destructive) {
                guard session.canManage, !busy else { return }
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        _ = try await session.request("/api/admin/friend-groups/action", "POST", ["id": group.id, "action":"delete"])
                        dismiss()
                        changed()
                    } catch { failure = error.toolboxMessage }
                }
            }
        }
        .task { await load() }.refreshable { await load() }
    }
    private func load() async {
        failure = ""
        do {
            let row = try await session.request("/api/friend-groups/\(group.id)").object("group")
            guard row.countValue("id") == group.id else { throw RainError.response }
            data = row
        } catch { if !Task.isCancelled { failure = error.toolboxMessage } }
    }
}

private struct GroupEditor: View {
    @EnvironmentObject private var session: CommunitySession
    @Environment(\.dismiss) private var dismiss
    @State private var form: GroupForm
    @State private var selection: PhotosPickerItem?
    @State private var errorText = ""
    @State private var busy = false
    private let previous: URL?
    private let saved: () -> Void
    private let basic: Bool
    init(row: RainJSON, basic: Bool = false, saved: @escaping () -> Void) {
        _form = State(initialValue: GroupForm(row))
        previous = CommunityHost.photo(row.text("qr_url"))
        self.saved = saved
        self.basic = basic
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField("群名称（最多 30 字）", text: $form.name)
                TextField("群号（最多 40 个字符）", text: $form.number).autocorrectionDisabled()
                Section {
                    TextField("功能说明（选填）", text: $form.description, axis: .vertical).lineLimit(3...12)
                } footer: { Text("\(form.description.utf16.count) / 1000") }
                Section("二维码") {
                    if let bytes = form.qr, let image = UIImage(data: bytes) {
                        Image(uiImage: image).resizable().scaledToFit().frame(height: 140)
                        Button("取消替换") { form.qr = nil; selection = nil }
                    } else if let previous {
                        AsyncImage(url: previous) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }.frame(height: 140)
                        Toggle("保存时移除二维码", isOn: $form.clearQR)
                    }
                    PhotosPicker("选择二维码", selection: $selection, matching: .images)
                }
                if session.admin && !basic {
                    Toggle("在广场显示", isOn: $form.visible)
                    TextField("排序（整数，可留空）", text: $form.sort).keyboardType(.numbersAndPunctuation)
                }
                if !errorText.isEmpty { Text(errorText).foregroundStyle(.red) }
            }
            .navigationTitle(form.id == nil ? "添加友群" : "修改友群").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
            .disabled(busy)
            .onChange(of: selection) { _, item in
                guard let item else { return }
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        guard let bytes = try await item.loadTransferable(type: Data.self) else { throw RainError.response }
                        form.qr = try FeedbackJPEG.compress(bytes)
                        form.clearQR = false
                        errorText = ""
                    } catch { errorText = error.toolboxMessage }
                }
            }
        }.interactiveDismissDisabled(busy)
    }
    private func save() {
        guard session.canManage, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await session.request("/api/admin/friend-groups/save", "POST", form.payload(includeManagement: session.admin && !basic))
                dismiss()
                saved()
            } catch { errorText = error.toolboxMessage }
        }
    }
}
