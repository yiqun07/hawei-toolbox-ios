import SwiftUI

struct LifeAdmin: View {
    @EnvironmentObject private var session: CommunitySession
    @StateObject private var page = LifePage()
    @State private var section = "places"
    @State private var status = "all"
    @State private var search = ""
    @State private var pending: Operation?
    @State private var combining: LifeRecord?
    @State private var keep = ""
    @State private var busy = false
    @State private var error: String?
    private let statuses = ["all":"全部","approved":"已公开","hidden":"已隐藏","merged":"已合并","open":"待处理","done":"已处理"]
    private var options: [String] {
        if section == "places" { return ["all","approved","hidden","merged"] }
        return section == "reviews" ? ["all","approved","hidden"] : ["open","done","all"]
    }
    private var path: String {
        var params = ["status": status]
        if section == "places" { params["q"] = search.trimmingCharacters(in: .whitespacesAndNewlines) }
        if section == "reviews" && Int(search) != nil { params["place_id"] = search }
        return LifeAPI.path(LifeAPI.management + section, params)
    }

    struct Operation: Identifiable {
        let id = UUID()
        let title: String
        let route: String
        let body: RainJSON
    }

    var body: some View {
        List {
            if session.canManage {
                Picker("管理模块", selection: Binding(get: { section }, set: { value in
                    section = value
                    status = value == "reports" ? "open" : "all"
                    search = ""
                })) {
                    Text("档案").tag("places")
                    Text("点评").tag("reviews")
                    Text("举报").tag("reports")
                }.pickerStyle(.segmented)
                Picker("状态", selection: $status) {
                    ForEach(options, id: \.self) { key in Text(statuses[key] ?? key).tag(key) }
                }
                if section == "places" { TextField("搜索档案", text: $search) }
                if section == "reviews" { TextField("按档案编号筛选", text: $search).keyboardType(.numberPad) }
                if busy { ProgressView("正在处理") }
                ForEach(page.rows) { row in adminRow(row) }
                if page.rows.isEmpty && page.error == nil && !page.loading { Text("暂无记录").foregroundStyle(.secondary) }
                LifeFooter(page: page) { next in await load(next) }
            } else { Text("当前账号没有管理权限。") }
        }
        .disabled(busy)
        .navigationTitle("生活点评管理")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: path + session.storageAccount) { await load(false, debounce: !search.isEmpty) }
        .refreshable { await load(false) }
        .alert("合并档案", isPresented: Binding(get: { combining != nil }, set: { if !$0 { combining = nil } }),
               presenting: combining) { row in
            TextField("保留的档案编号", text: $keep).keyboardType(.numberPad)
            Button("下一步") {
                guard let target = Int(keep), target > 0, target != row.id else { error = "请输入不同的有效档案编号。"; return }
                pending = Operation(title: "将 #\(row.id) \(row.title) 并入 #\(target)？保留 #\(target)，此操作不可撤销。",
                                    route: "place/merge", body: ["id":target,"absorb_id":row.id])
            }
            Button("取消", role: .cancel) {}
        } message: { row in Text("待合并的档案为 #\(row.id) \(row.title)。两边合计最多 3 张图片，不能有同一用户的重复评价。") }
        .confirmationDialog(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { value in
            Button("确认", role: .destructive) { perform(value) }
            Button("取消", role: .cancel) {}
        }
        .alert("管理操作", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") {}
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private func adminRow(_ row: LifeRecord) -> some View {
        let fields = row.fields
        let state = fields.text("status")
        let title = section == "places" ? row.title : fields.text("place_name")
        Section {
            HStack {
                Text("#\(row.id) " + title).font(.headline)
                Spacer()
                Text(statuses[state] ?? state).font(.caption).foregroundStyle(.secondary)
            }
            if section == "reports" {
                let kind = fields.text("target_type") == "place" ? "档案" : "点评"
                Text(kind + " #" + fields.text("target_id")).font(.subheadline)
                Text(fields.text("reason"))
                if !fields.text("body").isEmpty { Text(fields.text("body")) }
                if state == "open" { action(row.id, "report", "resolve", "标记为已处理") }
                if state == "done" { action(row.id, "report", "reopen", "重新打开") }
            } else {
                if section == "places" {
                    Text(fields.text("category") + " · " + fields.text("location"))
                    Button("查看该档案的点评") { search = String(row.id); section = "reviews"; status = "all" }
                } else {
                    Text(fields.text("nickname") + " · " + fields.text("rating") + " 星")
                    if !row.text.isEmpty { Text(row.text) }
                }
                ForEach(row.images) { image in
                    HStack {
                        LifePhoto(item: image)
                        Spacer()
                        Button("删除图片", role: .destructive) {
                            pending = Operation(title: "确认删除记录 #\(row.id) 的图片 #\(image.id)？", route: "image", body: ["id":image.id])
                        }
                    }.buttonStyle(.borderless)
                }
                if state != "merged" {
                    let route = section == "places" ? "place" : "review"
                    Menu("管理操作") {
                        if state == "hidden" { action(row.id, route, "restore", "恢复") }
                        if state == "approved" { action(row.id, route, "hide", "隐藏") }
                        if section == "places" {
                            Button("合并到其他档案") { keep = ""; combining = row }
                        }
                        action(row.id, route, "delete", "永久删除")
                    }
                }
            }
        }
    }

    private func action(_ id: Int, _ route: String, _ action: String, _ label: String) -> some View {
        Button(label, role: action == "delete" ? .destructive : nil) {
            pending = Operation(title: "确认\(label) #\(id)？", route: route, body: ["id":id,"action":action])
        }
    }
    private func perform(_ operation: Operation) {
        guard session.canManage, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await session.request(LifeAPI.management + operation.route, "POST", operation.body)
                await load(false)
            } catch { self.error = error.toolboxMessage }
        }
    }
    private func load(_ next: Bool, debounce: Bool = false) async {
        guard session.canManage else { return }
        await page.load(session, path: path, key: section, next: next, debounce: debounce)
    }
}
