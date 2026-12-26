import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

enum ClubPermissions {
    static func canPublish(_ account: RainJSON) -> Bool {
        account.flag("staff_admin") || account.flag("can_publish") ||
        account.flag("club_admin") || !account.object("club_admin").isEmpty
    }
    static func byline(_ row: RainJSON) -> String {
        let role = row.flag("author_staff") ? "平台管理员" : (row.flag("author_club_admin") ? "社团管理员" : "")
        return [row.text("club_name"), row.text("author_nickname"), role].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct ClubAsset: Identifiable {
    let id = UUID()
    var remote: Int?
    let name: String
    let size: Int
    var data: Data?
    var type: String?
    var url: URL?
    static let types = ["pdf", "jpg", "jpeg", "png", "gif", "webp", "txt", "md", "csv", "docx", "xlsx", "pptx", "zip"]
    static let mb = 1024 * 1024

    static func read(_ url: URL) throws -> ClubAsset {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard types.contains(url.pathExtension.lowercased()),
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...20 * mb).contains(size) else {
            throw AssessmentFailure.message("请检查文件格式和大小，单个附件最多 20 MB。")
        }
        let bytes = try Data(contentsOf: url)
        guard bytes.count == size else { throw AssessmentFailure.message("附件已变化，请重新选择。") }
        return ClubAsset(name: url.lastPathComponent, size: size, data: bytes,
                         type: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream")
    }
    func upload(image: Bool, club: Int?) throws -> (type: String, bytes: Data) {
        guard let data, !data.isEmpty, data.count <= (image ? 5 : 20) * Self.mb else { throw RainError.response }
        let boundary = "Club-" + UUID().uuidString
        var bytes = Data()
        func line(_ text: String) { bytes.append(contentsOf: (text + "\r\n").utf8) }
        func field(_ name: String, _ value: String) {
            line("--" + boundary)
            line("Content-Disposition: form-data; name=\"\(name)\"")
            line("")
            line(value)
        }
        if let club, club > 0 { field("club_id", String(club)) }
        field("kind", image ? "image" : "file")
        let filename = name.components(separatedBy: CharacterSet(charactersIn: "\"\\/\r\n")).joined(separator: "_")
        line("--" + boundary)
        line("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"")
        line("Content-Type: " + (type ?? "application/octet-stream"))
        line("")
        bytes.append(data)
        line("")
        line("--" + boundary + "--")
        return ("multipart/form-data; boundary=" + boundary, bytes)
    }
}

struct ClubDraft {
    let post: Bool
    let id: Int?
    let club: Int?
    var title: String
    var body: String
    var summary: String
    var category: String
    var pinned: Bool
    var location: String
    var link: String
    var starts: Bool
    var ends: Bool
    var start: Date
    var end: Date
    var note = ""
    var assets: [ClubAsset]
    var links: [[String:String]]
    var categories: [String] { post ? ["通知","讲座","活动","招新","竞赛提醒"] : ["竞赛","实验室","社团"] }
    var limit: Int { post ? 5000 : 20000 }

    init(section: String, row: RainJSON) {
        let isPost = section == "posts"
        post = isPost
        id = Int(row.text("id"))
        club = Int(row.text("club_id"))
        title = row.text("title")
        body = row.text("body")
        summary = row.text("summary")
        let kind = row.text(isPost ? "type" : "category")
        category = kind.isEmpty ? (isPost ? "通知" : "竞赛") : kind
        pinned = row.flag("is_pinned")
        location = row.text("location")
        link = row.text("link_url")
        starts = row.timestamp("start_at") != nil
        ends = row.timestamp("end_at") != nil
        start = row.timestamp("start_at") ?? Date()
        end = row.timestamp("end_at") ?? start.addingTimeInterval(3600)
        let all = row.rows(isPost ? "images" : "files")
        assets = all.filter { $0.text("kind") != "link" }.map {
            ClubAsset(remote: Int($0.text("id")), name: $0.text("name"), size: $0.countValue("size"),
                      url: CommunityHost.photo($0.text("url")))
        }
        links = all.filter { $0.text("kind") == "link" }.map { ["name": $0.text("name"), "url": $0.text("url")] }
    }
    static func validLink(_ value: String) -> Bool {
        guard value.utf16.count <= 1000, let url = URL(string: value), url.scheme == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return false }
        return true
    }
    func fields(staff: Bool) throws -> RainJSON {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(clean.utf16.count), body.utf16.count <= limit else {
            throw AssessmentFailure.message("请填写标题并检查标题和正文长度。")
        }
        var result: RainJSON = ["title": clean, "body": body.trimmingCharacters(in: .whitespacesAndNewlines)]
        if staff { result["is_pinned"] = pinned }
        if post {
            guard !starts || !ends || start <= end else { throw AssessmentFailure.message("结束时间不能早于开始时间。") }
            guard location.utf16.count <= 100, link.isEmpty || Self.validLink(link), assets.count <= 3 else {
                throw AssessmentFailure.message("地点最多 100 字，链接请使用 HTTPS，图片最多 3 张。")
            }
            result["type"] = category
            result["location"] = location
            result["link_url"] = link
            result["start_at"] = starts ? Int64(start.timeIntervalSince1970 * 1000) as Any : NSNull()
            result["end_at"] = ends ? Int64(end.timeIntervalSince1970 * 1000) as Any : NSNull()
        } else {
            guard summary.utf16.count <= 300, note.utf16.count <= 100,
                  assets.reduce(0, { $0 + $1.size }) <= 50 * ClubAsset.mb else {
                throw AssessmentFailure.message("摘要最多 300 字，更新说明最多 100 字，附件合计最多 50 MB。")
            }
            result["category"] = category
            result["summary"] = summary
            result["links"] = links
            if id != nil { result["edit_note"] = note }
        }
        return result
    }
}

struct ClubEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: CommunitySession
    @State private var draft: ClubDraft
    @State private var picking = false
    @State private var photo: PhotosPickerItem?
    @State private var linkName = ""
    @State private var linkURL = ""
    @State private var busy = false
    @State private var failure = ""
    @State private var progress = ""
    private let staff: Bool
    private let section: String
    private let completed: () -> Void
    init(section: String, staff: Bool, row: RainJSON, completed: @escaping () -> Void) {
        self.section = section
        self.staff = staff
        self.completed = completed
        _draft = State(initialValue: ClubDraft(section: section, row: row))
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("分类", selection: $draft.category) {
                        ForEach(draft.categories, id: \.self) { Text($0) }
                    }
                    TextField("标题（必填，最多 80 字）", text: $draft.title, axis: .vertical)
                    if !draft.post { TextField("摘要（最多 300 字）", text: $draft.summary, axis: .vertical) }
                    if staff { Toggle("置顶", isOn: $draft.pinned) }
                    else if draft.pinned { Text("当前已置顶，置顶状态由平台管理员管理。").font(.footnote) }
                } footer: {
                    if staff && draft.id == nil { Text("使用平台管理员身份直接发布，无需选择社团。") }
                }
                Section("正文") {
                    TextField("填写正文", text: $draft.body, axis: .vertical).lineLimit(5...28)
                    Text("\(draft.body.utf16.count) / \(draft.limit)").font(.caption)
                        .foregroundStyle(draft.body.utf16.count > draft.limit ? .red : .secondary)
                }
                if draft.post { event }
                else if draft.id != nil { TextField("本次更新说明（最多 100 字）", text: $draft.note, axis: .vertical) }
                attachments
                if !draft.post { links }
                if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
                if busy { ProgressView(progress) }
            }
            .navigationTitle((draft.id == nil ? "发布" : "编辑") + (draft.post ? "帖子" : "资料"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(draft.id == nil ? "发布" : "保存") { save() } }
            }
            .disabled(busy)
            .fileImporter(isPresented: $picking, allowedContentTypes: ClubAsset.types.compactMap { UTType(filenameExtension: $0) }) { result in
                guard case .success(let url) = result else { return }
                busy = true
                progress = "读取附件"
                Task {
                    defer { busy = false }
                    do {
                        let asset = try await Task.detached { try ClubAsset.read(url) }.value
                        guard draft.assets.reduce(asset.size, { $0 + $1.size }) <= 50 * ClubAsset.mb else {
                            throw AssessmentFailure.message("附件总大小不能超过 50 MB。")
                        }
                        draft.assets.append(asset); failure = ""
                    } catch { failure = error.toolboxMessage }
                }
            }
            .onChange(of: photo) { _, pick in
                guard let pick, !busy, draft.assets.count < 3 else { return }
                busy = true
                progress = "处理图片"
                Task {
                    defer { busy = false; photo = nil }
                    do {
                        guard let raw = try await pick.loadTransferable(type: Data.self) else { throw RainError.response }
                        let data = try FeedbackJPEG.compress(raw)
                        draft.assets.append(ClubAsset(name: "photo.jpg", size: data.count, data: data, type: "image/jpeg"))
                        failure = ""
                    } catch { failure = error.toolboxMessage }
                }
            }
        }.interactiveDismissDisabled(busy)
    }
    private var event: some View {
        Section("活动信息") {
            TextField("地点（选填）", text: $draft.location)
            TextField("报名或群链接（HTTPS）", text: $draft.link).keyboardType(.URL).textInputAutocapitalization(.never)
            Toggle("开始时间", isOn: $draft.starts)
            if draft.starts { DatePicker("开始", selection: $draft.start) }
            Toggle("结束时间", isOn: $draft.ends)
            if draft.ends { DatePicker("结束", selection: $draft.end) }
        }
    }
    private var attachments: some View {
        Section {
            ForEach(draft.assets) { asset in
                HStack {
                    if draft.post {
                        if let data = asset.data, let image = UIImage(data: data) {
                            Image(uiImage: image).resizable().scaledToFit().frame(width: 54, height: 54)
                        } else if let url = asset.url {
                            AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }.frame(width: 54, height: 54)
                        }
                    }
                    Text(asset.name.isEmpty ? "图片" : asset.name).lineLimit(2)
                    Spacer()
                    Button("移除", role: .destructive) { draft.assets.removeAll { $0.id == asset.id } }.buttonStyle(.borderless)
                }
            }
            if draft.post {
                PhotosPicker("添加图片", selection: $photo, matching: .images).disabled(draft.assets.count >= 3)
            } else { Button("添加附件") { picking = true } }
        } footer: { Text(draft.post ? "最多 3 张，发布或保存时上传。" : "支持 PDF、图片、文本、Office 文档和 ZIP。单个文件最多 20 MB，合计最多 50 MB。保存时上传。") }
    }
    private var links: some View {
        Section("外部链接") {
            ForEach(draft.links.indices, id: \.self) { index in
                HStack {
                    Text(draft.links[index]["name"] ?? "")
                    Spacer()
                    Button("移除", role: .destructive) { draft.links.remove(at: index) }.buttonStyle(.borderless)
                }
            }
            TextField("链接名称", text: $linkName)
            TextField("https://", text: $linkURL).keyboardType(.URL).textInputAutocapitalization(.never)
            Button("添加链接") {
                guard ClubDraft.validLink(linkURL), (1...100).contains(linkName.utf16.count) else {
                    failure = "请填写不超过 100 字的名称和有效的 HTTPS 链接。"; return
                }
                draft.links.append(["name": linkName, "url": linkURL])
                linkName = ""; linkURL = ""; failure = ""
            }
        }
    }
    private func save() {
        guard session.signedIn, !busy else { return }
        guard linkName.isEmpty && linkURL.isEmpty else { failure = "请先添加链接或清除未添加的内容。"; return }
        busy = true
        let generation = session.generation
        progress = "正在保存"
        Task {
            defer { busy = false }
            do {
                guard generation == session.generation else { throw CancellationError() }
                var body = try draft.fields(staff: staff)
                for index in draft.assets.indices where draft.assets[index].remote == nil {
                    guard generation == session.generation else { throw CancellationError() }
                    progress = "上传 \(index + 1) / \(draft.assets.count)"
                    let upload = try draft.assets[index].upload(image: draft.post, club: staff ? draft.club : nil)
                    let result = try await session.request("/api/club/upload", "POST", upload: upload)
                    guard let id = Int(result.text("id")), id > 0 else { throw RainError.response }
                    draft.assets[index].remote = id
                }
                body[draft.post ? "image_ids" : "file_ids"] = draft.assets.compactMap(\.remote)
                guard generation == session.generation else { throw CancellationError() }
                let path = "/api/club/" + section + (draft.id.map { "/\($0)" } ?? "")
                _ = try await session.request(path, draft.id == nil ? "POST" : "PUT", body)
                dismiss()
                completed()
            } catch { failure = error.toolboxMessage }
        }
    }
}

struct ClubHistory: View {
    let id: Int
    @EnvironmentObject private var session: CommunitySession
    @State private var records: [RainJSON] = []
    @State private var busy = true
    @State private var failure = ""
    var body: some View {
        List {
            if busy { ProgressView() }
            else if !failure.isEmpty { Text(failure); Button("重试") { Task { await load() } } }
            else if records.isEmpty { Text("暂无历史版本") }
            ForEach(records.indices, id: \.self) { i in
                let row = records[i]
                DisclosureGroup {
                    Text(row.text("title")).bold()
                    Text(row.text("category"))
                    if !row.text("note").isEmpty { Text("更新说明 · " + row.text("note")) }
                    if !row.text("summary").isEmpty { Text(row.text("summary")) }
                    Text(row.text("body")).textSelection(.enabled)
                    ForEach(row.rows("files").indices, id: \.self) { n in
                        Label(row.rows("files")[n].text("name"), systemImage: "paperclip")
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(row.text("editor_nickname").isEmpty ? "历史版本" : row.text("editor_nickname"))
                        if let date = row.timestamp("created_at") { Text(date, style: .date).font(.caption) }
                    }
                }
            }
        }.navigationTitle("历史版本").task { await load() }
    }
    private func load() async {
        busy = true
        failure = ""
        defer { busy = false }
        do { records = try await session.request("/api/club/materials/\(id)/revisions").rows("revisions") }
        catch { if !Task.isCancelled { failure = error.toolboxMessage } }
    }
}
