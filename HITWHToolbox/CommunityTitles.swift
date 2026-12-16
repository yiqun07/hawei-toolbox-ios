import SwiftUI

struct CommunityTitle: Identifiable {
    let row: RainJSON
    var id: Int { row.countValue("id") }
    var name: String { [row.text("icon"), row.text("name")].filter { !$0.isEmpty }.joined(separator: " ") }
    var equipped: Bool { row.flag("equipped") }
    var owned: Bool { row.flag("owned") }
    var active: Bool { ["active", ""].contains(row.text("status")) }
    var redeemable: Bool { active && !owned && row.text("mode") == "redeem" && row.flag("can_redeem") }
    var unavailableReason: String? {
        guard !owned else { return nil }
        if !active { return "这个称号已停用，暂时不能获得。" }
        switch row.text("mode") {
        case "exclusive": return "专属称号由管理员发放给个人，不能用兑换券解锁。"
        case "rank": return "贡献榜称号按榜单自动发放与收回，不能用兑换券解锁。"
        default: return redeemable ? nil : "暂时不能兑换这个称号。"
        }
    }
    var expiration: String? {
        guard owned, let expiry = row.timestamp("expires_at") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "M 月 d 日"
        return "有效至 " + formatter.string(from: expiry)
    }
    var status: String { !active ? "已停用" : equipped ? "佩戴中" : owned ? "已拥有" : "未解锁" }
    var method: String {
        switch row.text("mode") {
        case "exclusive": return "专属 · 管理员发放"
        case "rank":
            let board = row.text("board") == "month" ? "月榜" : "总榜"
            let start = row.text("rank_min"), end = row.text("rank_max")
            let range = start == end ? start : start + "～" + end
            return board + " · 第 " + range + " 名"
        default: return "兑换券兑换（1 张）"
        }
    }

    static func chip(_ row: RainJSON) -> RainJSON {
        var result: RainJSON = ["name": row.text("title")]
        for key in ["icon","color_from","color_to","text_color"] { result[key] = row.text("title_" + key) }
        return result
    }
}

extension CommunitySession {
    func updateTitle(_ title: CommunityTitle, redeem: Bool, tickets: Int) async throws {
        guard signedIn, title.id > 0 else { throw RainError.response }
        if redeem {
            guard title.redeemable, tickets > 0 else {
                throw AssessmentFailure.message(title.unavailableReason ?? "兑换券不足，暂时无法解锁。")
            }
            _ = try await request("/api/titles/\(title.id)/redeem", "POST")
        } else {
            guard title.owned else { throw AssessmentFailure.message("你还没有拥有这个称号。") }
            _ = try await request("/api/me/title", "POST", ["title_id": title.equipped ? 0 : title.id])
        }
    }
}

struct TitleChip: View {
    let row: RainJSON
    var locked = false
    var tile = false

    private func color(_ key: String, fallback: UInt32) -> Color {
        let hex = row.text(key).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = (hex.count == 6 ? UInt32(hex, radix: 16) : nil) ?? fallback
        return Color(red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }

    var body: some View {
        if !row.text("name").isEmpty {
            let colors = locked ? [Color.gray, Color.gray.opacity(0.8)] :
                [color("color_from", fallback: 0x2B6CB0), color("color_to", fallback: 0x1A4E86)]
            Text(CommunityTitle(row: row).name)
                .font(tile ? .subheadline.bold() : .caption2.bold()).lineLimit(tile ? 2 : 1)
                .minimumScaleFactor(0.72).multilineTextAlignment(.center)
                .foregroundStyle(locked ? .white : color("text_color", fallback: 0xFFFFFF))
                .padding(.horizontal, 7).padding(.vertical, tile ? 8 : 3)
                .frame(maxWidth: tile ? .infinity : nil, minHeight: tile ? 55 : nil)
                .background(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: tile ? 13 : 8))
        }
    }
}

struct CommunityTitles: View {
    @EnvironmentObject private var session: CommunitySession
    var body: some View {
        Group {
            if session.signedIn { TitleGallery().id(session.storageAccount) }
            else { NativeCommunity() }
        }.navigationTitle("我的称号").navigationBarTitleDisplayMode(.inline)
    }
}

private struct TitleGallery: View {
    @EnvironmentObject private var session: CommunitySession
    @State private var tickets = 0
    @State private var titles: [CommunityTitle] = []
    @State private var selection: CommunityTitle?
    @State private var filter = 0
    @State private var loading = true
    @State private var error: String?
    @State private var revision = UUID()
    private var filtered: [CommunityTitle] { titles.filter { filter == 0 || $0.owned == (filter == 2) } }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("我的兑换券", systemImage: "ticket.fill").foregroundStyle(.tint)
                        Spacer()
                        Text("\(tickets) 张").bold().monospacedDigit()
                    }.font(.title3)
                    Text("可通过反馈建议或管理员发放获得。1 张兑换券可解锁 1 个称号，每次只能佩戴一个。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding().background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
                Picker("筛选", selection: $filter) {
                    Text("全部").tag(0)
                    Text("未拥有").tag(1)
                    Text("已拥有").tag(2)
                }.pickerStyle(.segmented)
                if let error { Text(error); Button("重试") { Task { await load() } } }
                else if loading { ProgressView() }
                else if filtered.isEmpty { ContentUnavailableView("暂无符合条件的称号", systemImage: "medal") }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 18) {
                    ForEach(filtered) { title in
                        Button {
                            selection = title
                        } label: {
                            VStack {
                                TitleChip(row: title.row, locked: !title.owned, tile: true)
                                Text(title.status).font(.caption).foregroundStyle(title.equipped ? Color.accentColor : .secondary)
                            }
                        }.buttonStyle(.plain).disabled(loading)
                    }
                }
            }.padding()
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $selection) { title in
            TitleActions(title: title, tickets: tickets) {
                selection = nil
                titles = []
                await load()
                try? await session.refresh()
            }.presentationDetents([.medium, .large])
        }
    }
    private func load() async {
        let key = UUID()
        revision = key
        loading = true
        defer { if key == revision { loading = false } }
        do {
            let result = try await session.request("/api/titles")
            guard key == revision, !Task.isCancelled else { return }
            titles = result.rows("titles").map(CommunityTitle.init).filter { $0.id > 0 }
            tickets = result.countValue("tickets")
            error = nil
        } catch { if key == revision && !Task.isCancelled { self.error = error.toolboxMessage } }
    }
}

private struct TitleActions: View {
    let title: CommunityTitle
    let tickets: Int
    let updated: () async -> Void
    @EnvironmentObject private var session: CommunitySession
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack { TitleChip(row: title.row); Spacer(); Text(title.status) }
                    let detail = title.row.text("description")
                    if !detail.isEmpty { Text(detail) }
                    Text(title.method).foregroundStyle(.secondary)
                    if let expiration = title.expiration { Text(expiration) }
                    if !title.owned { Text("当前兑换券 \(tickets) 张") }
                }
                if title.owned {
                    Button(title.equipped ? "卸下" : "佩戴") { submit(redeem: false) }
                } else if title.redeemable {
                    Button("解锁（消耗 1 张兑换券）") { confirm = true }.disabled(tickets < 1)
                    if tickets < 1 { Text("兑换券不足，还差 1 张").foregroundStyle(.secondary) }
                } else if let reason = title.unavailableReason {
                    Text(reason).foregroundStyle(.secondary)
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("称号详情").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() } }
            .alert("用 1 张兑换券解锁「\(title.name)」？", isPresented: $confirm) {
                Button("解锁") { submit(redeem: true) }
                Button("取消", role: .cancel) {}
            } message: { Text("解锁后永久拥有，不会自动佩戴。") }
            .disabled(busy).interactiveDismissDisabled(busy)
        }
    }
    private func submit(redeem: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await session.updateTitle(title, redeem: redeem, tickets: tickets)
                await updated()
            } catch { self.error = error.toolboxMessage }
        }
    }
}
