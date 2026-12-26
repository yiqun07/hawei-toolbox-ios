import SwiftUI
import WebKit
import UniformTypeIdentifiers

enum HomeLayout {
    static let standard = "labs,rainClassroom,files,teachers,wish,video"
    static let selectable = Module.allCases.filter { $0 != .community }
    static func weight(_ module: Module, compact: Bool = false) -> Int {
        !compact && [.labs, .rainClassroom, .files].contains(module) ? 2 : 1
    }
    static func cards(_ order: String, compact: Bool = false) -> [Module] {
        var result: [Module] = []
        for id in order.split(separator: ",") {
            if let m = Module(rawValue: String(id)), selectable.contains(m), !result.contains(m), used(result, compact: compact) + weight(m, compact: compact) <= 10 { result.append(m) }
        }
        return result.isEmpty ? [.labs] : result
    }
    static func used(_ items: [Module], compact: Bool = false) -> Int { items.reduce(0) { $0 + weight($1, compact: compact) } }
    static func rows(_ items: [Module], compact: Bool = false) -> [[Module]] {
        var rows: [[Module]] = []
        for item in items {
            if let last = rows.last, used(last, compact: compact) + weight(item, compact: compact) <= 2 { rows[rows.count - 1].append(item) }
            else { rows.append([item]) }
        }
        return rows
    }
}

struct HomeCardIcon: View {
    let module: Module
    let size: CGFloat

    private var imageName: String? {
        switch module {
        case .files: "FileSpace"
        case .rainClassroom: "RainClassroom"
        default: nil
        }
    }

    var body: some View {
        Group {
            if let imageName {
                Image(imageName).resizable().scaledToFit()
            } else {
                Image(systemName: module.card.icon)
                    .font(.system(size: size * 0.52))
                    .foregroundStyle(module.card.color)
            }
        }
        .frame(width: size, height: size)
        .background(module.card.color.opacity(0.13))
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28))
        .accessibilityHidden(true)
    }
}

struct HomeEditor: View {
    @Binding var order: String
    @EnvironmentObject private var features: FeatureSettings
    @Environment(\.dismiss) private var dismiss
    @AppStorage("home.compact") private var compact = false
    // Keep the full configured order even if the larger layout temporarily hides its tail.
    private var items: [Module] { HomeLayout.cards(order, compact: true) }

    private func save(_ items: [Module]) {
        order = items.map(\.rawValue).joined(separator: ",")
    }

    var body: some View {
        NavigationStack {
            List {
                Toggle("全部使用双列小卡", isOn: $compact)
                if HomeLayout.used(items, compact: compact) > 10 {
                    Text("标准布局最多显示 10 格，超出的卡片会暂时隐藏。切回双列小卡可以恢复显示。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("已用 \(HomeLayout.used(items, compact: compact))/10 格") {
                    ForEach(items) { item in
                        HStack {
                            Button("移出" + item.card.title, systemImage: "minus.circle.fill") {
                                save(items.filter { $0 != item })
                            }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                            .tint(.red).disabled(items.count == 1)
                            HomeCardIcon(module: item, size: 30)
                            Text(item.card.title)
                            NewCardLabel(module: item)
                            if let pair = HomeLayout.rows(items, compact: compact).first(where: { $0.count == 2 && $0.contains(item) }),
                               let left = items.firstIndex(of: pair[0]), let right = items.firstIndex(of: pair[1]) {
                                Button("左右换位", systemImage: "arrow.left.arrow.right") {
                                    var copy = items
                                    copy.swapAt(left, right)
                                    save(copy)
                                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                            if features.disabled.contains(item) {
                                Text("已关闭").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onMove { source, target in
                        var copy = items
                        copy.move(fromOffsets: source, toOffset: target)
                        save(copy)
                    }
                }
                Section("添加到首页") {
                    ForEach(HomeLayout.selectable.filter { !items.contains($0) && !features.disabled.contains($0) }) { item in
                        Button {
                            save(items + [item])
                        } label: {
                            HStack {
                                Image(systemName: "plus.circle.fill").foregroundStyle(.green)
                                HomeCardIcon(module: item, size: 30)
                                Text(item.card.title)
                                NewCardLabel(module: item)
                                Spacer()
                                Text("\(HomeLayout.weight(item, compact: compact)) 格").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(HomeLayout.used(items, compact: compact) + HomeLayout.weight(item, compact: compact) > 10)
                    }
                }
                Button("恢复默认布局") { order = HomeLayout.standard }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("编辑首页")
            .toolbar { Button("完成") { dismiss() } }
        }
    }
}

private struct BehaviorEntry: Codable, Identifiable {
    var id = UUID()
    let title: String
    var note: String?
    var category: String?
    let points: Decimal
    let date: Date
}

private struct BehaviorLedger {
    private(set) var entries: [BehaviorEntry]
    var total: Decimal { entries.reduce(Decimal.zero) { $0 + $1.points } }

    init(_ data: Data) throws {
        entries = data.isEmpty ? [] : try JSONDecoder().decode([BehaviorEntry].self, from: data)
        guard entries.allSatisfy({ !$0.points.isNaN && $0.points > 0 }),
              Set(entries.map(\.id)).count == entries.count, !total.isNaN else { throw Failure.invalid }
    }

    enum Failure: Error { case invalid }

    static func parse(_ input: String) -> Decimal? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = (trimmed.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? trimmed)
            .replacingOccurrences(of: ",", with: ".")
        guard number.range(of: #"^\+?([0-9]+(\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil,
              number.filter(\.isNumber).count <= 38,
              let value = Decimal(string: number, locale: Locale(identifier: "en_US_POSIX")),
              !value.isNaN, value > 0 else { return nil }
        return value
    }

    mutating func add(title: String, note: String, points: Decimal, category: String = "其他") throws {
        var sum = total, amount = points, result = Decimal.zero
        guard !points.isNaN, points > 0, NSDecimalAdd(&result, &sum, &amount, .plain) == .noError else {
            throw Failure.invalid
        }
        let row = BehaviorEntry(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                                category: category, points: points, date: .now)
        entries.insert(row, at: 0)
    }

    mutating func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    mutating func clear() { entries.removeAll() }

    func encoded() throws -> Data {
        try JSONEncoder().encode(entries)
    }
}

private struct BehaviorCSV: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    let bytes: Data
    init(configuration: ReadConfiguration) throws { bytes = configuration.file.regularFileContents ?? Data() }
    init(_ entries: [BehaviorEntry]) {
        func cell(_ s: String) -> String {
            let text = s.trimmingCharacters(in:.whitespacesAndNewlines)
            let prefix = text.first.map { "=+-@".contains($0) } == true ? "'" : ""
            return "\"" + prefix + text.replacingOccurrences(of:"\"",with:"\"\"") + "\""
        }
        let rows = entries.map { entry in
            [entry.date.ISO8601Format(), cell(entry.category ?? "其他"), cell(entry.title),
             NSDecimalNumber(decimal:entry.points).stringValue, cell(entry.note ?? "")].joined(separator:",")
        }
        bytes = Data(("\u{feff}日期,分类,项目,分值,备注\r\n" + rows.joined(separator:"\r\n")).utf8)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents:bytes)
    }
}

struct BehaviorRecords: View {
    @AppStorage("behavior.entries") private var data = Data()
    @State private var title = ""
    @State private var points = ""
    @State private var note = ""
    @State private var confirmingClear = false
    @State private var exporting = false
    @State private var exportFile: BehaviorCSV?
    @State private var category = "其他"
    private let categories = ["学习", "志愿实践", "文体活动", "学生工作", "其他"]
    @State private var previous: (before: Data, after: Data)?
    @State private var error: String?
    @FocusState private var focused: Field?
    private enum Field { case points, title, note }
    private var score: Decimal? { BehaviorLedger.parse(points) }

    private func update(allowUndo: Bool = false, _ change: (inout BehaviorLedger) throws -> Void) {
        do {
            var ledger = try BehaviorLedger(data)
            try change(&ledger)
            let next = try ledger.encoded()
            previous = allowUndo ? (data, next) : nil
            data = next
            error = nil
        } catch {
            self.error = "未能保存，请检查分值。原有记录已保留。"
        }
    }

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    CampusBrowser(title: "哈威日常行为分网站", url: URL(string: "http://2ketang.hitwh.edu.cn/")!)
                } label: {
                    Label("打开学校查分网站", systemImage: "globe")
                }
                .accessibilityIdentifier("behavior.school")
                NavigationLink("网页版手记与云同步") {
                    CampusBrowser(title:"云端行为分", url: URL(string:"#/behavior",relativeTo:CommunityHost.root)!.absoluteURL)
                }
            } footer: {
                Text("请连接校园网后查询。学校记录可能延迟更新。网页版单独登录和同步，以下本机手记不会自动上传。")
            }

            if let ledger = try? BehaviorLedger(data) {
                Section {
                    LabeledContent("本机合计", value: "\(NSDecimalNumber(decimal: ledger.total).stringValue) 分")
                        .font(.headline).monospacedDigit()
                        .accessibilityIdentifier("behavior.total")
                    let month = ledger.entries.filter { Calendar.current.isDate($0.date,equalTo:.now,toGranularity:.month) }
                    LabeledContent("本月",value:NSDecimalNumber(decimal:month.reduce(Decimal.zero) { $0 + $1.points }).stringValue + " 分")
                    if !ledger.entries.isEmpty {
                        DisclosureGroup("分类统计") {
                            ForEach(categories,id:\.self) { cat in
                                let group = ledger.entries.filter { ($0.category ?? "其他") == cat }
                                if !group.isEmpty {
                                    LabeledContent(cat,value:NSDecimalNumber(decimal:group.reduce(Decimal.zero) { $0 + $1.points }).stringValue + " 分")
                                }
                            }
                        }
                    }
                    Picker("分类", selection:$category) {
                        ForEach(categories,id:\.self) { Text($0) }
                    }
                    TextField("分值（必填）", text: $points).keyboardType(.decimalPad).focused($focused, equals: .points)
                        .accessibilityIdentifier("behavior.points")
                    if !points.isEmpty && score == nil {
                        Text("请输入大于 0 的分值，例如 1.5。").font(.footnote).foregroundStyle(.red)
                    }
                    TextField("项目名称（选填）", text: $title).focused($focused, equals: .title)
                    TextField("备注（选填）", text: $note, axis: .vertical).focused($focused, equals: .note)
                    Button("添加记录", systemImage: "plus.circle.fill") {
                        guard let score else { return }
                        update { try $0.add(title: title, note: note, points: score, category: category) }
                        guard error == nil else { return }
                        focused = nil
                        title = ""; points = ""; note = ""
                    }
                    .disabled(score == nil)
                    .accessibilityIdentifier("behavior.add")
                }
                Section("明细 · \(ledger.entries.count) 条") {
                    if let previous, previous.after == data {
                        HStack {
                            Text("已删除一条记录").foregroundStyle(.secondary)
                            Spacer()
                            Button("撤销") {
                                guard data == previous.after else { return }
                                data = previous.before
                                self.previous = nil
                            }.buttonStyle(.borderless)
                        }
                    }
                    if ledger.entries.isEmpty {
                        Text("还没有记录。输入分值即可记一笔。").foregroundStyle(.secondary)
                    }
                    ForEach(ledger.entries) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            LabeledContent(row.title.isEmpty ? "加分记录" : row.title,
                                           value: "+\(NSDecimalNumber(decimal: row.points).stringValue) 分")
                            if let note = row.note, !note.isEmpty { Text(note).font(.subheadline) }
                            Text((row.category ?? "其他") + " · " + row.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("删除", systemImage: "trash", role: .destructive) {
                                update(allowUndo: true) { $0.remove(row.id) }
                            }
                        }
                    }
                    if !ledger.entries.isEmpty {
                        Button("导出 CSV",systemImage:"square.and.arrow.up") {
                            exportFile = BehaviorCSV(ledger.entries)
                            exporting = true
                        }
                        Button("清空本机记录", role: .destructive) { confirmingClear = true }
                    }
                }
            } else {
                Text("无法读取本机记录。已保留原始数据，暂停写入以免覆盖。").foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle("日常行为分")
        .fileExporter(isPresented:$exporting, document:exportFile, contentType:.commaSeparatedText, defaultFilename:"日常行为分") { result in
            if case .failure = result { error = "无法导出文件，请重试。" }
            exportFile = nil
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { focused = nil }
            }
        }
        .confirmationDialog("清空本机全部加分记录？此操作无法撤销。", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { update { $0.clear() } }
        }
    }
}

struct NewCardLabel: View {
    let module: Module
    @AppStorage("cards.seen.majors") private var majorsSeen = false
    @AppStorage("cards.seen.groups") private var groupsSeen = false
    @AppStorage("cards.seen.manual") private var manualSeen = false
    var body: some View {
        if (module == .majors && !majorsSeen) || (module == .groups && !groupsSeen) || (module == .manual && !manualSeen) {
            Text("NEW").font(.caption2.bold()).foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 2).background(.orange, in: Capsule())
        }
    }
}

struct ToolboxCredits: View {
    var body: some View {
        List {
            Section("哈威工具箱") {
                LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                Link("项目源码与许可", destination: URL(string: "https://github.com/jumaoQAQ/hitwh-toolbox")!)
            }
            Section {
                NavigationLink("使用说明与常见问题") { ToolboxGuide() }
                NavigationLink("更新日志") { ToolboxChanges() }
            }
            Section("学习资料") { Text("习思想简答背诵手册 · 窈冥"); Text("马原刷题 · c_kiter") }
            Section("感谢早期贡献者") { Text("栋梁之才、墩猫、季秋羽、路飞、千夏、_aso_、长空") }
            NavigationLink("支持作者") { SupportAuthor() }
        }.navigationTitle("关于与致谢")
    }
}

struct SupportAuthor: View {
    var body: some View {
        List {
            Section("感谢赞赏支持") {
                Text("南下、风、清弦、片叶沾身、Isac、Toward dusk、Chromium 30元")
                Text("赞赏完全自愿，用于项目经费。累计赞赏满 20 元可通过意见反馈联系橘猫，凭截图申请 1～8 字的红色渐变专属称号，由管理员审核。")
                    .font(.footnote).foregroundStyle(.secondary)
                DisclosureGroup("查看原作者赞赏码") {
                    Image("SupportCode").resizable().scaledToFit().accessibilityLabel("橘猫 QAQ 微信赞赏码")
                }
            }
        }.navigationTitle("支持作者")
    }
}

struct HomePreferences: View {
    @AppStorage("home.compact") private var compact = false
    @AppStorage("home.voteButton") private var floating = true
    @AppStorage("cards.recommend.ideas") private var recommend = true
    @AppStorage("home.card.order") private var order = HomeLayout.standard
    @AppStorage("appearance") private var appearance = "system"
    @State private var editor = false
    @State private var resetting = false
    @State private var cleared = false

    var body: some View {
        Form {
            Section {
                Toggle("全部使用双列小卡", isOn: $compact)
                Toggle("显示右下角投票按钮", isOn: $floating)
                Button("管理首页卡片") { editor = true }
            } footer: {
                Text("关闭浮动按钮后仍可从功能卡或更多功能进入投票。布局仅保存在本机。")
            }
            Section {
                Button("清除网页和图片缓存") {
                    URLCache.shared.removeAllCachedResponses()
                    Task {
                        await WKWebsiteDataStore.default().removeData(
                            ofTypes: [WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeDiskCache], modifiedSince: .distantPast)
                        cleared = true
                    }
                }
                Button("恢复默认设置", role: .destructive) { resetting = true }
            } footer: { Text("清除缓存不会退出账号，也不会删除下载、实验记录或草稿。") }
        }.navigationTitle("首页与偏好设置")
        .sheet(isPresented: $editor) { HomeEditor(order: $order) }
        .alert("缓存已清除", isPresented: $cleared) { Button("好") {} }
        .confirmationDialog("恢复默认布局、投票按钮、推荐与跟随系统外观？", isPresented: $resetting, titleVisibility: .visible) {
            Button("恢复默认设置", role: .destructive) {
                compact = false; floating = true; recommend = true
                order = HomeLayout.standard; appearance = "system"
            }
        } message: { Text("账号、功能开关和个人数据保持不变。") }
    }
}
