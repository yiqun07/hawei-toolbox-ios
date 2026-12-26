import SwiftUI

enum LifeAPI {
    static let root = "/api/life/"
    static let management = "/api/admin/life/"
    static let categories = ["学子餐厅","学苑餐厅","校园小店","实验室","生活服务","校外美食","出行住宿","景点打卡","社团活动"]
    static let maxBytes = 500_000

    static func path(_ base: String, _ params: [String:String]) -> String {
        var parts = URLComponents()
        parts.path = base
        let items = params.sorted { $0.key < $1.key }.compactMap { key,value in
            value.isEmpty ? nil : URLQueryItem(name: key, value: value)
        }
        if !items.isEmpty { parts.queryItems = items }
        return (parts.string ?? base).replacingOccurrences(of: "+", with: "%2B")
    }

    // The API stores off-campus places as 周边. Keep the same rule for browsing and editing.
    static func fixedZone(_ category: String) -> String? {
        switch category {
        case "学子餐厅", "学苑餐厅", "校园小店", "实验室": "校内"
        case "校外美食", "景点打卡", "社团活动": "周边"
        default: nil
        }
    }
    static func zoneLabel(_ zone: String) -> String { zone == "周边" ? "校外" : zone }
    static func stall(_ category: String) -> Bool { categories.prefix(2).contains(category) }

    static func validName(_ name: String, category: String) -> Bool {
        let value = name.filter { !$0.isWhitespace }
        if value.isEmpty || name.count > 42 { return false }
        if value.range(of: #"^(哈工大[（(]?威海[）)]?)?(学子|学苑)?(食堂|餐厅|餐饮中心)?([一二三四五六七八九十0-9]+[楼层Ff])?(整体|全部|档口|窗口|大厅)?$"#, options: .regularExpression) != nil { return false }
        return !stall(category) || !value.contains(category == "学子餐厅" ? "学苑" : "学子")
    }

    static func multipart(_ jpeg: Data, place: Bool) throws -> (type: String, bytes: Data) {
        guard !jpeg.isEmpty, jpeg.count <= maxBytes else { throw AssessmentFailure.message("单张照片不能超过 500 KB。") }
        let boundary = "Life-" + UUID().uuidString
        var data = Data()
        func line(_ value: String) { data.append(contentsOf: (value + "\r\n").utf8) }
        line("--" + boundary)
        line("Content-Disposition: form-data; name=\"purpose\"")
        line("")
        line(place ? "place" : "review")
        line("--" + boundary)
        line("Content-Disposition: form-data; name=\"file\"; filename=\"photo.jpg\"")
        line("Content-Type: image/jpeg")
        line("")
        data.append(jpeg)
        line("")
        line("--" + boundary + "--")
        return ("multipart/form-data; boundary=" + boundary, data)
    }

    static func photoURL(_ value: String) -> URL? {
        CommunityHost.photo(value)
    }

    static func summary(_ row: RainJSON) -> String {
        guard let avg = Double(row.text("avg")), avg.isFinite else { return "暂无评分" }
        return avg.formatted(.number.precision(.fractionLength(1)))
    }
}

struct LifeRecord: Identifiable {
    let id: Int
    let fields: RainJSON
    init?(_ fields: RainJSON) {
        guard let id = Int(fields.text("id")), id > 0 else { return nil }
        self.id = id
        self.fields = fields
    }
    var images: [LifeRecord] { fields.rows("images").compactMap(LifeRecord.init) }
    var cover: LifeRecord? { LifeRecord(fields.object("cover")) ?? images.first }
    var top: LifeRecord? { LifeRecord(fields.object("top_review")) }
    var title: String { fields.text("name") }
    var text: String { fields.text("body") }
    var score: Int { fields.countValue("my_rating") }
    var canLike: Bool { !text.isEmpty || !images.isEmpty }
}

enum LifeSort: String, CaseIterable {
    case standard = "default", new, avg, count, unrated
    var label: String {
        switch self {
        case .standard: "默认排序"
        case .new: "最近点评"
        case .avg: "评分最高"
        case .count: "评价最多"
        case .unrated: "未评优先"
        }
    }
}

struct LifeQuery: Equatable {
    var keyword = ""
    var category = "" {
        didSet { if LifeAPI.fixedZone(category) != nil { zone = "" } }
    }
    var zone = ""
    var filter = "all"
    var sort = LifeSort.standard

    var path: String {
        LifeAPI.path(LifeAPI.root + "places", ["keyword": keyword.trimmingCharacters(in: .whitespacesAndNewlines),
            "category": category, "zone": LifeAPI.fixedZone(category) ?? zone,
            "filter": filter, "sort": sort.rawValue])
    }
}

@MainActor
final class LifePage: ObservableObject {
    @Published private(set) var rows: [LifeRecord] = []
    @Published private(set) var loading = false
    @Published private(set) var more = false
    @Published var error: String?
    // Metadata and rows always belong to the same first page and account.
    @Published private(set) var metadata: RainJSON = [:]
    private var requestID = UUID()
    private var current = ""
    private var offset = 0

    func load(_ session: CommunitySession, path: String, key: String, next: Bool = false,
              debounce: Bool = false, minimum: Int = 20) async {
        let identity = session.storageAccount + ":" + path
        if next && (current != identity || !more || loading) { return }
        let id = UUID()
        requestID = id
        if current != identity {
            rows = []
            metadata = [:]
            more = false
            current = identity
            offset = 0
        }
        error = nil
        loading = true
        defer { if id == requestID { loading = false } }
        let start = next ? offset : 0
        do {
            if debounce { try await Task.sleep(for: .milliseconds(300)) }
            var resultRows: [LifeRecord] = next ? rows : []
            var seen = Set(resultRows.map(\.id))
            var firstPage: RainJSON?
            var position = start
            var hasMore = false
            repeat {
                try Task.checkCancellation()
                guard requestID == id, session.storageAccount + ":" + path == current else { return }
                let url = path + (path.contains("?") ? "&" : "?") + "limit=20&offset=\(position)"
                let json = try await session.request(url)
                guard id == requestID, !Task.isCancelled else { return }
                guard let data = (json[key] ?? json["items"] ?? json["list"] ?? json["rows"]) as? [RainJSON] else {
                    throw AssessmentFailure.message("列表返回格式与接口说明不一致。")
                }
                if position == 0 { firstPage = json.filter { $0.key != key } }
                let batch = data.compactMap(LifeRecord.init)
                guard batch.count == data.count else { throw AssessmentFailure.message("记录缺少有效编号。") }
                let added = batch.filter { seen.insert($0.id).inserted }
                resultRows.append(contentsOf: added)
                position += batch.count
                hasMore = !added.isEmpty && (json["has_more"] == nil ? batch.count == 20 : json.flag("has_more"))
            } while !next && minimum > 20 && hasMore && position < minimum
            if let firstPage { metadata = firstPage }
            rows = resultRows
            offset = position
            more = hasMore
        } catch { if requestID == id && !Task.isCancelled { self.error = error.toolboxMessage } }
    }
}

struct LifeFooter: View {
    @ObservedObject var page: LifePage
    let load: (Bool) async -> Void
    var body: some View {
        if page.loading { ProgressView("正在加载") }
        else if let error = page.error {
            Text(error).foregroundStyle(.secondary)
            Button("重试") { Task { await load(false) } }
        } else if page.more {
            Button("加载更多") { Task { await load(true) } }
                .onAppear { Task { await load(true) } }
        }
    }
}

struct LifeStars: View {
    let score: Int
    let choose: (Int) -> Void
    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { value in
                Button { choose(value) } label: {
                    Image(systemName: value <= score ? "star.fill" : "star")
                        .foregroundStyle(.orange).frame(minWidth: 34, minHeight: 44)
                }.buttonStyle(.borderless).accessibilityLabel("\(value) 星")
                    .accessibilityValue(score == value ? "已选择" : "")
            }
        }
    }
}

struct LifePhoto: View {
    let item: LifeRecord
    var edge: CGFloat = 72
    @State private var data: Data?
    @State private var preview = false
    @State private var failed = false
    @State private var retry = 0
    var body: some View {
        Button {
            if data != nil { preview = true } else { retry += 1 }
        } label: {
            Group {
                if let data, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if failed { Image(systemName: "arrow.clockwise") }
                else { ProgressView() }
            }.frame(width: edge, height: edge).background(.quaternary)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.borderless).accessibilityLabel(failed ? "重新加载照片" : "查看大图")
        .task(id: "\(item.id)-\(retry)") {
            failed = false
            data = nil
            let source = item.fields.text("url")
            guard let url = LifeAPI.photoURL(source.isEmpty ? item.fields.text("thumbnail_url") : source) else { failed = true; return }
            do {
                let network = URLSession(configuration: .ephemeral, delegate: SameOriginRedirect(), delegateQueue: nil)
                defer { network.finishTasksAndInvalidate() }
                var req = URLRequest(url: url, timeoutInterval: 20)
                req.setValue("ios", forHTTPHeaderField: "X-Client")
                let (bytes, response) = try await network.data(for: req)
                guard (response as? HTTPURLResponse)?.statusCode == 200, bytes.count <= 2_000_000,
                      UIImage(data: bytes) != nil else { throw RainError.response }
                if !Task.isCancelled { data = bytes }
            } catch { if !Task.isCancelled { failed = true } }
        }
        .sheet(isPresented: $preview) { if let data { PhotoPreview(data: data) } }
    }
}

struct LifePhotos: View {
    let images: [LifeRecord]
    var body: some View {
        if !images.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack { ForEach(images) { LifePhoto(item: $0) } }
            }
        }
    }
}

struct LifeFavoriteButton: View {
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(selected ? "已收藏" : "收藏", systemImage: selected ? "heart.fill" : "heart")
                .labelStyle(.titleAndIcon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? Color.white : Color.pink)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(selected ? Color.pink : Color.pink.opacity(0.12), in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selected ? "取消收藏" : "收藏档案")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
