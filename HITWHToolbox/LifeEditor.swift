import SwiftUI
import PhotosUI

private struct LifeAttachment: Identifiable {
    let id = UUID()
    var record: LifeRecord?
    var data: Data?
    var uploaded: Int?
    var imageID: Int? { record?.id ?? uploaded }
}

enum LifeEdit {
    case place(LifeRecord?, String)
    case review(Int, LifeRecord?, Int)
    case report(String, Int)

    var placeMode: Bool { if case .place = self { return true }; return false }
    var reporting: Bool { if case .report = self { return true }; return false }
    var title: String {
        switch self {
        case .place(let old, _): old == nil ? "创建档案" : "编辑档案"
        case .review(_, let old, _): old == nil ? "写点评" : "修改点评"
        case .report(let kind, _): kind == "place" ? "举报档案" : "举报点评"
        }
    }
}

struct LifeEditor: View {
    @EnvironmentObject private var session: CommunitySession
    @Environment(\.dismiss) private var dismiss
    let mode: LifeEdit
    let saved: (RainJSON) -> Void
    @State private var name = ""
    @State private var category = ""
    @State private var zone = "校内"
    @State private var location = ""
    @State private var text = ""
    @State private var score = 0
    @State private var attachments: [LifeAttachment] = []
    @State private var picks: [PhotosPickerItem] = []
    @State private var localPreview: Data?
    @State private var processing = false
    @State private var sending = false
    @State private var error: String?

    init(_ mode: LifeEdit, saved: @escaping (RainJSON) -> Void) {
        self.mode = mode
        self.saved = saved
        let old: LifeRecord?
        switch mode {
        case .place(let row, let selected):
            old = row
            _category = State(initialValue: row?.fields.text("category") ?? (selected.isEmpty ? LifeAPI.categories[0] : selected))
            _zone = State(initialValue: row?.fields.text("zone") ?? (selected == "出行住宿" ? "周边" : "校内"))
            _location = State(initialValue: row?.fields.text("location") ?? "")
            _name = State(initialValue: row?.title ?? "")
        case .review(_,let row,let stars):
            old = row
            _score = State(initialValue: row?.fields.countValue("rating") ?? stars)
            _text = State(initialValue: row?.text ?? "")
        case .report: old = nil
        }
        _attachments = State(initialValue: (old?.images ?? []).map { LifeAttachment(record: $0) })
    }

    private var valid: Bool {
        if mode.placeMode {
            return LifeAPI.validName(name, category: category) && !location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && location.count <= 70
        }
        if mode.reporting { return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= 500 }
        return score > 0 && text.count <= 500
    }

    var body: some View {
        NavigationStack {
            Form {
                if mode.placeMode { placeFields }
                else {
                    if !mode.reporting {
                        Section("我的评分") { LifeStars(score: score) { score = $0 } }
                    }
                    Section {
                        TextField(mode.reporting ? "请说明原因" : "分享你的体验（选填）", text: $text, axis: .vertical)
                            .lineLimit(4...10)
                    } footer: { Text("\(text.count) / 500") }
                }
                if !mode.reporting { photoFields }
                if let error { Text(error).foregroundStyle(.red) }
                if sending { ProgressView("正在提交") }
            }
            .disabled(sending || processing)
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(sending) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(mode.reporting ? "提交" : "保存") { Task { await submit() } }
                        .disabled(!valid || sending || processing || !picks.isEmpty || !session.signedIn)
                }
            }
        }
        .interactiveDismissDisabled(sending)
        .task(id: picks) { await prepare() }
        .sheet(isPresented: Binding(get: { localPreview != nil }, set: { if !$0 { localPreview = nil } })) {
            if let localPreview { PhotoPreview(data: localPreview) }
        }
    }

    @ViewBuilder private var placeFields: some View {
        Section {
            Picker("分类", selection: $category) {
                ForEach(LifeAPI.categories, id: \.self) { Text($0).tag($0) }
            }
            if LifeAPI.fixedZone(category) == nil {
                Picker("范围", selection: $zone) { Text("校内").tag("校内"); Text(LifeAPI.zoneLabel("周边")).tag("周边") }
            }
            TextField(LifeAPI.stall(category) ? "档口名称" : "名称", text: $name)
            TextField(LifeAPI.stall(category) ? "楼层和窗口号" : "地址或集合点", text: $location, axis: .vertical)
            if !name.isEmpty && !LifeAPI.validName(name, category: category) {
                Text("请填写具体名称，不能只写食堂或楼层。").foregroundStyle(.red)
            }
        } header: { Text("档案信息") } footer: {
            Text("名称最多 42 字，位置最多 70 字。请勿填写私人住址或联系方式。")
        }
    }

    private var photoFields: some View {
        Section {
            if !attachments.isEmpty {
                HStack(spacing: 12) {
                    ForEach(attachments) { pic in
                        ZStack(alignment: .topTrailing) {
                            if let record = pic.record { LifePhoto(item: record, edge: 62) }
                            else if let data = pic.data, let image = UIImage(data: data) {
                                Button { localPreview = data } label: {
                                    Image(uiImage: image).resizable().scaledToFill().frame(width: 62,height: 62)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                            }
                            Button { attachments.removeAll { $0.id == pic.id } } label: {
                                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.7)).padding(4)
                            }.accessibilityLabel("移除图片")
                        }
                    }
                }.buttonStyle(.borderless)
            }
            if processing { ProgressView("正在处理照片") }
            if attachments.count < 3 {
                PhotosPicker(selection: $picks, maxSelectionCount: 3 - attachments.count, selectionBehavior: .ordered, matching: .images) {
                    Label("添加图片（\(attachments.count)/3）", systemImage: "photo.badge.plus")
                }
            }
        } footer: {
            Text((mode.placeMode ? "首张作为封面。" : "可以只打分或配图。") + "照片将压缩至 500 KB 以内，点保存后上传，请遮挡个人信息。")
        }
    }

    private func prepare() async {
        guard !picks.isEmpty else { return }
        processing = true
        error = nil
        defer { processing = false; picks = [] }
        do {
            for item in picks.prefix(3 - attachments.count) {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw RainError.response }
                let compressed = try await Task.detached(priority: .userInitiated) {
                    try FeedbackJPEG.compress(data, maxBytes: LifeAPI.maxBytes)
                }.value
                try Task.checkCancellation()
                attachments.append(LifeAttachment(data: compressed))
            }
        } catch { self.error = error.toolboxMessage }
    }

    private func submit() async {
        guard !sending, !processing, valid, session.signedIn else { return }
        sending = true
        error = nil
        let account = session.storageAccount
        defer { sending = false }
        do {
            for index in attachments.indices where attachments[index].imageID == nil {
                guard let data = attachments[index].data else { throw RainError.response }
                let upload = try LifeAPI.multipart(data, place: mode.placeMode)
                let reply = try await session.request("/api/life/images", "POST", upload: upload)
                guard session.storageAccount == account,
                      let id = (LifeRecord(reply.object("image")) ?? LifeRecord(reply))?.id ?? Int(reply.text("image_id")), id > 0 else { throw RainError.response }
                attachments[index].uploaded = id
            }
            let ids = attachments.compactMap(\.imageID)
            guard ids.count == attachments.count, ids.count <= 3, session.storageAccount == account else { throw RainError.response }
            let result: RainJSON
            switch mode {
            case .place(let old, _):
                var body: RainJSON = ["category": category, "zone": LifeAPI.fixedZone(category) ?? zone,
                                      "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
                                      "location": location.trimmingCharacters(in: .whitespacesAndNewlines)]
                if let old {
                    body = body.filter { old.fields.text($0.key) != ($0.value as? String) }
                    if ids != old.images.map(\.id) { body["image_ids"] = ids }
                    result = body.isEmpty ? [:] : try await session.request("/api/life/places/\(old.id)", "PATCH", body)
                } else {
                    body["image_ids"] = ids
                    result = try await session.request("/api/life/places", "POST", body)
                }
            case .review(let placeID, let old, _):
                var body: RainJSON = ["place_id": placeID, "rating": score]
                if text != (old?.text ?? "") { body["body"] = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                if ids != (old?.images.map(\.id) ?? []) { body["image_ids"] = ids }
                result = try await session.request("/api/life/reviews", "POST", body)
            case .report(let kind,let id):
                result = try await session.request("/api/life/reports","POST",["target_id": id,"target_type":kind,"reason":text.trimmingCharacters(in: .whitespacesAndNewlines)])
            }
            guard session.storageAccount == account else { return }
            saved(result)
            dismiss()
        } catch { self.error = error.toolboxMessage }
    }
}
