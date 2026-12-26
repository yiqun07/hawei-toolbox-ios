import SwiftUI
import PhotosUI
import ImageIO

enum FeedbackJPEG {
    static func compress(_ data: Data, maxBytes: Int = 880640) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw RainError.response }
        for dimension in [1280, 1024, 820, 720, 520] {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: dimension
            ] as CFDictionary) else { break }
            for quality in [0.80,0.72,0.62,0.52] {
                if let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: quality), jpeg.count <= maxBytes { return jpeg }
            }
        }
        throw AssessmentFailure.message("无法压缩这张图片，请换一张试试。")
    }
}

struct FeedbackPhotos: View {
    @Binding var images: [Data]
    @Binding var processing: Bool
    var imageOnlyAllowed = true
    @State private var picks: [PhotosPickerItem] = []
    @State private var error: String?
    @State private var preview: Data?
    var body: some View {
        Section {
            HStack(spacing: 12) {
                ForEach(images.indices, id: \.self) { index in
                    if let image = UIImage(data: images[index]) {
                        Button { preview = images[index] } label: {
                            Image(uiImage: image).resizable().scaledToFill().frame(width: 72, height: 72).clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }.overlay(alignment: .topTrailing) {
                            Button("移除图片", systemImage: "xmark.circle.fill") { images.remove(at: index) }
                                .labelStyle(.iconOnly).symbolRenderingMode(.palette).foregroundStyle(.white,.black.opacity(0.65))
                                .padding(3)
                        }
                    }
                }
                if processing { ProgressView() }
            }.buttonStyle(.borderless).disabled(processing)
            if images.count < 3 {
                PhotosPicker(selection: $picks, maxSelectionCount: 3 - images.count, matching: .images) {
                    Label("添加图片（\(images.count)/3）", systemImage: "photo.badge.plus")
                }.disabled(processing)
            }
            if let error { Text(error).foregroundStyle(.red) }
        } footer: { Text(imageOnlyAllowed ? "图片会自动压缩，提交前请遮挡个人信息。可仅提交图片。" : "最多 3 张图片，提交前请遮挡个人信息。") }
        .task(id: picks) {
            guard !picks.isEmpty else { return }
            processing = true
            error = nil
            defer { processing = false; picks = [] }
            for pick in picks.prefix(3 - images.count) {
                do {
                    guard let data = try await pick.loadTransferable(type: Data.self) else { throw RainError.response }
                    let jpeg = try await Task.detached(priority: .userInitiated) { try FeedbackJPEG.compress(data) }.value
                    try Task.checkCancellation()
                    images.append(jpeg)
                } catch { if !Task.isCancelled { self.error = error.toolboxMessage } }
            }
        }
        .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            if let preview { PhotoPreview(data: preview) }
        }
    }
}

struct PhotoPreview: View {
    let data: Data
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            if let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit().toolbar { Button("完成") { dismiss() } }
            }
        }
    }
}

struct AdminPhoto: View {
    let key: String
    var source: CommunitySession.PhotoSource = .feedback
    var title = "查看反馈图片"
    @EnvironmentObject private var session: CommunitySession
    @State private var data: Data?
    @State private var error: String?
    @State private var show = false
    @State private var loading = false
    var body: some View {
        Button {
            if data != nil { show = true; return }
            loading = true
            Task {
                defer { loading = false }
                do {
                    data = try await session.feedbackImage(key: key, source: source)
                    show = true
                    error = nil
                } catch { self.error = error.toolboxMessage }
            }
        } label: { Label(loading ? "正在读取" : title, systemImage: "photo") }
        .buttonStyle(.borderless).disabled(loading)
        .sheet(isPresented: $show) { if let data { PhotoPreview(data: data) } }
        if let error { Text(error).font(.footnote).foregroundStyle(.red) }
    }
}

struct TicketGrant: View {
    let name: String
    let send: (Int, String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var amount = 1
    @State private var reason = ""
    @State private var confirm = false
    @State private var sending = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                LabeledContent("接收人", value: name)
                Stepper("数量 \(amount) 张", value: $amount, in: 1...100)
                TextField("原因（选填）", text: $reason, axis: .vertical)
                if let error { Text(error).foregroundStyle(.red) }
                Button("发放兑换券") { confirm = true }
            }
            .navigationTitle("发兑换券")
            .toolbar { Button("取消") { dismiss() } }
            .disabled(sending).interactiveDismissDisabled(sending)
            .alert("确认给「\(name)」发放 \(amount) 张兑换券？", isPresented: $confirm) {
                Button("发放") {
                    guard !sending else { return }
                    sending = true
                    Task {
                        defer { sending = false }
                        do { try await send(amount, reason); dismiss() } catch { self.error = error.toolboxMessage }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { Text("每条反馈只能发放一次。") }
        }
    }
}

enum CommunityImages {
    static func keys(_ row: RainJSON) -> [String] {
        let keys = row.rows("images").map { $0.text("key") } + (row["images"] as? [String] ?? [])
        return Array(keys.filter { !$0.isEmpty && !$0.contains("..") }.prefix(3))
    }
    static func add(_ images: [Data], to body: inout RainJSON) throws {
        guard images.count <= 3, images.allSatisfy({ !$0.isEmpty && $0.count <= 880640 }) else {
            throw AssessmentFailure.message("请选择最多 3 张压缩后的图片。")
        }
        if !images.isEmpty { body["images"] = images.map { ["mime":"image/jpeg","data":$0.base64EncodedString()] } }
    }
}

struct ReplyImages: View {
    let row: RainJSON
    var body: some View {
        let keys = CommunityImages.keys(row)
        ForEach(keys.indices, id: \.self) { index in
            AdminPhoto(key:keys[index],source:.reply,title:"回复图片 \(index+1)").id(keys[index])
        }
    }
}

struct StarInput: View {
    @Binding var value: Int
    var body: some View {
        HStack {
            ForEach(1...5, id: \.self) { star in
                Button { value = star } label: {
                    Image(systemName: star <= value ? "star.fill" : "star").font(.title2)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }.accessibilityLabel("\(star) 星")
            }
        }.tint(.orange).buttonStyle(.borderless)
    }
}

private struct StickerPreview: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }
    func updateUIView(_ view: UIImageView, context: Context) {
        if view.image !== image { view.image = image }
    }
}

struct StickerImage: View {
    let id: Int
    var version = 0
    @State private var image: UIImage?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Group {
            if let image { StickerPreview(image: image) }
            else { Image(systemName: "face.smiling").foregroundStyle(.secondary) }
        }.accessibilityLabel("评价表情")
        .task(id: "\(id)-\(version)-\(still)") {
            image = nil
            guard id > 0, let url = CommunityHost.api("/api/stickers/\(id)/image?v=\(version)"),
                  let (data,response) = try? await URLSession.shared.data(from: url),
                  response.url?.host == url.host, response.url?.scheme == "https",
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 2_000_000,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
            let count = CGImageSourceGetCount(source)
            var frames: [UIImage] = []
            var duration = 0.0
            for i in 0..<(still || count > 80 ? 1 : count) {
                guard !Task.isCancelled, let frame = CGImageSourceCreateThumbnailAtIndex(source, i, [
                    kCGImageSourceCreateThumbnailFromImageAlways:true, kCGImageSourceThumbnailMaxPixelSize:160
                ] as CFDictionary) else { return }
                frames.append(UIImage(cgImage:frame))
                let meta = CGImageSourceCopyPropertiesAtIndex(source,i,nil) as? [CFString:Any]
                let gif = meta?[kCGImagePropertyGIFDictionary] as? [CFString:Any]
                duration += max(0.03, gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1)
                await Task.yield()
            }
            image = frames.count > 1 ? UIImage.animatedImage(with:frames,duration:duration) : frames.first
        }
    }
}

struct PublishedSticker: View {
    let id: Int
    let version: Int
    @EnvironmentObject private var session: CommunitySession
    @State private var status = ""
    @State private var saving = false
    var body: some View {
        VStack(alignment: .leading) {
            StickerImage(id: id,version: version).frame(width: 108,height: 108)
            if session.signedIn {
                Button("存入我的表情包") {
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            _ = try await session.request("/api/stickers/\(id)/save","POST")
                            status = "已保存"
                        } catch { status = error.toolboxMessage }
                    }
                }.buttonStyle(.borderless).disabled(saving || status == "已保存")
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            }
        }.font(.footnote)
    }
}

struct StickerLibrary: View {
    @Binding var selected: Int?
    @EnvironmentObject private var session: CommunitySession
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [LifeRecord] = []
    @State private var status = ""
    @State private var busy = false
    @State private var picker: PhotosPickerItem?
    @State private var pending: Int?

    var body: some View {
        List {
            Section {
                NavigationLink("表情包商店") {
                    StickerStore().id(session.storageAccount)
                }
                PhotosPicker("上传表情包", selection: $picker, matching: .images)
                if busy { ProgressView() }
                if !status.isEmpty { Text(status).font(.footnote) }
            } footer: { Text("审核通过后即可用于评价。GIF 请控制在 1.4 MB 以内。") }
            ForEach(rows) { row in
                let item = row.fields
                let state = item.text("status")
                Button {
                    selected = row.id
                    dismiss()
                } label: {
                    HStack {
                        StickerImage(id: row.id,version: Int(item.text("ver")) ?? 0).frame(width:80,height:80)
                        Text(["approved":"使用","rejected":"未通过","removed":"已下架"][state] ?? "审核中")
                        Spacer()
                        if row.id == selected { Image(systemName:"checkmark") }
                    }
                }.disabled(state != "approved")
                .swipeActions { Button("移除",role:.destructive) { pending = row.id } }
            }
        }
        .disabled(busy)
        .navigationTitle("我的表情包")
        .task { await reload() }
        .confirmationDialog("从表情库移除？", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),presenting:pending) { id in
            Button("移除",role:.destructive) {
                Task {
                    busy = true
                    defer { busy = false }
                    do {
                        _ = try await session.request("/api/stickers/mine/\(id)","DELETE")
                        if selected == id { selected = nil }
                        rows.removeAll { $0.id == id }
                    } catch { status = error.toolboxMessage }
                }
            }
        }
        .onChange(of:picker) { _, item in
            guard let item else { return }
            let account = session.generation
            busy = true
            Task {
                defer { busy = false; picker = nil }
                do {
                    guard let bytes = try await item.loadTransferable(type:Data.self),
                          let src = CGImageSourceCreateWithData(bytes as CFData,nil) else { throw RainError.response }
                    let data: Data
                    let mime: String
                    if bytes.starts(with:Data("GIF8".utf8)) {
                        guard bytes.count <= 1_450_000 else { throw AssessmentFailure.message("GIF 文件过大。") }
                        data = bytes
                        mime = "image/gif"
                    } else {
                        guard let frame = CGImageSourceCreateThumbnailAtIndex(src,0,[
                            kCGImageSourceCreateThumbnailFromImageAlways:true,
                            kCGImageSourceCreateThumbnailWithTransform:true,
                            kCGImageSourceThumbnailMaxPixelSize:240
                        ] as CFDictionary), let png = UIImage(cgImage:frame).pngData() else { throw RainError.response }
                        data = png
                        mime = "image/png"
                    }
                    guard account == session.generation else { return }
                    _ = try await session.request("/api/stickers","POST",["mime":mime,"data":"data:\(mime);base64," + data.base64EncodedString()])
                    await reload()
                } catch { status = error.toolboxMessage }
            }
        }
    }
    private func reload() async {
        do {
            rows = try await session.request("/api/stickers/mine").rows("stickers").compactMap(LifeRecord.init)
            status = rows.isEmpty ? "暂时没有表情包" : ""
        } catch { status = error.toolboxMessage }
    }
}

private struct StickerStore: View {
    @EnvironmentObject private var session: CommunitySession
    @State private var order = "latest"
    @State private var items: [LifeRecord] = []
    @State private var saved = Set<Int>()
    @State private var pending: LifeRecord?
    @State private var loading = false
    @State private var saving = false
    @State private var failure = ""
    var body: some View {
        ScrollView {
            Picker("排序", selection: $order) {
                Text("最新").tag("latest")
                Text("最热").tag("hot")
            }.pickerStyle(.segmented)
            if !failure.isEmpty {
                Text(failure).font(.footnote)
                Button("重试") { Task { await load() } }
            }
            if loading || saving { ProgressView().padding() }
            else if items.isEmpty && failure.isEmpty {
                ContentUnavailableView("暂无已审核的表情包", systemImage: "face.smiling")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 12)], spacing: 12) {
                ForEach(items) { row in
                    let owned = saved.contains(row.id) || row.fields.flag("owned")
                    Button { pending = row } label: {
                        VStack(spacing: 8) {
                            StickerImage(id: row.id, version: row.fields.countValue("ver")).frame(height: 78)
                            Label(owned ? "已添加" : "添加", systemImage: owned ? "checkmark" : "plus").font(.caption.bold())
                        }.frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
                    }.disabled(owned)
                }
            }
        }
        .padding(.horizontal).navigationTitle("表情包商店").navigationBarTitleDisplayMode(.inline)
        .disabled(saving)
        .task(id: order) { await load() }
        .refreshable { await load() }
        .confirmationDialog("添加到我的表情包？", isPresented: Binding(get: { pending != nil },
            set: { if !$0 { pending = nil } }), titleVisibility: .visible, presenting: pending) { row in
            Button("添加") {
                guard !saving, session.signedIn else { return }
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        _ = try await session.request("/api/stickers/\(row.id)/save", "POST", [:])
                        saved.insert(row.id)
                        failure = ""
                    } catch { failure = error.toolboxMessage }
                }
            }
        }
    }
    private func load() async {
        let active = order
        loading = true
        failure = ""
        items = []
        defer { if active == order { loading = false } }
        do {
            let result = try await session.request("/api/stickers/store?sort=" + active)
            guard active == order, !Task.isCancelled else { return }
            items = result.rows("stickers").compactMap(LifeRecord.init)
        } catch { if !Task.isCancelled { failure = error.toolboxMessage } }
    }
}
