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
