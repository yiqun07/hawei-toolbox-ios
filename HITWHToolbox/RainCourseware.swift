import SwiftUI
import CryptoKit

enum RainExport {
    static let root = URL.documentsDirectory.appending(path: "哈威工具箱课件", directoryHint: .isDirectory)

    static func downloads() -> [URL] {
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                         options: [.skipsHiddenFiles]) else { return [] }
        return files.compactMap { value in
            guard let url = value as? URL, url.pathExtension.lowercased() == "pdf",
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return url
        }
    }

    static func name(_ value: String) -> String {
        let segments = value.components(separatedBy: CharacterSet(charactersIn: "/:\\?*<>|\"").union(.controlCharacters))
        let safe = segments.joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return safe.isEmpty ? "课件" : String(safe.prefix(40))
    }

    static func file(course: RainCourse, lesson: RainLesson) -> URL {
        let fingerprint = SHA256.hash(data: Data((course.id + ":" + lesson.id).utf8))
            .prefix(5).map { String(format: "%02x", $0) }.joined()
        return root.appending(path: name(course.title), directoryHint: .isDirectory)
            .appending(path: name(lesson.title) + "-" + fingerprint + ".pdf")
    }

    static func export(api: RainAPI, course: RainCourse, lesson: RainLesson, urls: [URL],
                       progress: @MainActor (Int) -> Void) async throws -> URL {
        guard !urls.isEmpty else { throw RainError.slidesUnavailable }
        let manager = FileManager.default
        let output = file(course: course, lesson: lesson)
        let directory = output.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appending(path: "." + UUID().uuidString + ".partial")
        defer { try? manager.removeItem(at: temporary) }
        var pageBounds = CGRect(x: 0, y: 0, width: 960, height: 720)
        guard let writer = CGContext(temporary as CFURL, mediaBox: &pageBounds, nil) else { throw RainError.response }
        do {
            for (index, url) in urls.enumerated() {
                try Task.checkCancellation()
                let data = try await api.image(at: url)
                try autoreleasepool {
                    guard let image = UIImage(data: data)?.cgImage else { throw RainError.response }
                    let scale = min(pageBounds.width / CGFloat(image.width), pageBounds.height / CGFloat(image.height))
                    let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                    let bounds = CGRect(x: (pageBounds.width - size.width) / 2, y: (pageBounds.height - size.height) / 2,
                                        width: size.width, height: size.height)
                    writer.beginPDFPage(nil)
                    writer.setFillColor(gray: 1, alpha: 1)
                    writer.fill(pageBounds)
                    writer.draw(image, in: bounds)
                    writer.endPDFPage()
                }
                await progress(index + 1)
            }
        } catch {
            writer.closePDF()
            throw error
        }
        writer.closePDF()
        try Task.checkCancellation()
        guard let document = CGPDFDocument(temporary as CFURL), document.numberOfPages == urls.count else { throw RainError.response }
        if manager.fileExists(atPath: output.path) {
            _ = try manager.replaceItemAt(output, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: output)
        }
        return output
    }
}

struct RainLessons: View {
    let api: RainAPI
    let course: RainCourse
    @State private var items: [RainLesson] = []
    @State private var page = 0
    @State private var loading = false
    @State private var hasMore = true
    @State private var error: String?
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var exported: Set<String> = []
    @State private var progress: String?
    @State private var completed: [URL] = []
    @State private var failures: [String] = []
    @State private var share: RainPDF?
    @State private var job: Task<Void, Never>?
    @State private var packing = false

    var body: some View {
        List {
            if let progress {
                Section {
                    ProgressView(progress)
                    Button("停止导出", role: .destructive) { job?.cancel() }
                }
            } else if !completed.isEmpty || !failures.isEmpty {
                Section {
                    if !completed.isEmpty {
                        Text("已保存 \(completed.count) 节课件")
                        if completed.count == 1, let first = completed.first {
                            ShareLink("分享 PDF", item: first)
                        } else {
                            ShareLink("分享 \(completed.count) 个 PDF", items: completed)
                            Button(packing ? "正在打包…" : "打包成 ZIP 分享") { archive() }.disabled(packing)
                        }
                        NavigationLink("下载管理") { CampusDownloads() }
                    }
                    if !failures.isEmpty {
                        DisclosureGroup("\(failures.count) 节未导出") {
                            ForEach(Array(failures.enumerated()), id: \.offset) { _, message in Text(message) }
                        }
                    }
                }
            }
            Section("课堂记录 · \(items.count) 节") {
                ForEach(items) { item in
                    if selecting {
                        HStack {
                            NavigationLink { RainSlideViewer(api: api, course: course, lesson: item) } label: {
                                row(item).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Button {
                                if !selection.insert(item.id).inserted { selection.remove(item.id) }
                            } label: {
                                Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
                            }.buttonStyle(.borderless).accessibilityLabel(selection.contains(item.id) ? "取消勾选" : "勾选导出")
                        }
                    } else {
                        NavigationLink { RainSlideViewer(api: api, course: course, lesson: item) } label: { row(item) }
                    }
                }
            }.disabled(progress != nil)
            if loading { ProgressView("正在加载课堂记录") }
            if let error { Text(error).foregroundStyle(.secondary) }
            if !loading, hasMore {
                Button(error == nil ? "加载更多" : "重试") { Task { await load() } }
            }
            if !loading, items.isEmpty, !hasMore { Text("暂无课件记录。").foregroundStyle(.secondary) }
        }
        .navigationTitle(course.title + " · 课件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(selecting ? "取消" : "批量导出") {
                    selecting.toggle()
                    selection.removeAll()
                }.disabled(items.isEmpty || progress != nil || packing)
            }
            if selecting && progress == nil {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button(selection.count == items.count ? "取消全选" : "全选") {
                        selection = selection.count == items.count ? [] : Set(items.map(\.id))
                    }
                    Spacer()
                    Button("导出 (\(selection.count))") {
                        let lessons = items.filter { selection.contains($0.id) }
                        job = Task { await export(lessons) }
                    }.disabled(selection.isEmpty || loading)
                }
            }
        }
        .sheet(item: $share) { item in ShareSheet(url: item.url) }
        .task {
            if page == 0 { await load() }
            refreshExported()
        }
        .onDisappear { job?.cancel() }
    }

    private func row(_ item: RainLesson) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title.isEmpty ? "课堂课件" : item.title).font(.headline)
            HStack {
                if let date = item.date { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                if exported.contains(item.id) { Label("已导出", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            }.font(.footnote).foregroundStyle(.secondary)
        }.padding(.vertical, 5)
    }

    private func refreshExported() {
        exported = Set(items.filter { FileManager.default.fileExists(atPath: RainExport.file(course: course, lesson: $0).path) }.map(\.id))
    }

    private func load() async {
        guard !loading && hasMore else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await api.lessons(course, page: page)
            var seen = Set(items.map(\.id))
            let fresh = result.items.filter { seen.insert($0.id).inserted }
            items.append(contentsOf: fresh)
            hasMore = result.more && (result.items.isEmpty || !fresh.isEmpty)
            page += 1
            error = nil
            refreshExported()
        } catch {
            if !Task.isCancelled { self.error = error.toolboxMessage }
        }
    }

    private func export(_ lessons: [RainLesson]) async {
        guard progress == nil else { return }
        error = nil
        completed = []
        failures = []
        defer {
            progress = nil
            selecting = !selection.isEmpty
            job = nil
        }
        for (index, item) in lessons.enumerated() {
            if Task.isCancelled { return }
            let label = "\(index + 1)/\(lessons.count) · " + (item.title.isEmpty ? "课堂课件" : item.title)
            progress = label
            do {
                let urls = try await api.slides(item).urls
                let url = try await RainExport.export(api: api, course: course, lesson: item, urls: urls) { page in
                    progress = "\(label) · 第 \(page)/\(urls.count) 页"
                }
                completed.append(url)
                exported.insert(item.id)
                selection.remove(item.id)
            } catch {
                if Task.isCancelled { return }
                failures.append(label + " · " + error.toolboxMessage)
            }
        }
    }

    private func archive() {
        packing = true
        let files = completed
        let name = RainExport.name(course.title) + "_课件"
        Task {
            defer { packing = false }
            do {
                let url = try await Task.detached { try CampusFiles.archive(files, name: name) }.value
                share = RainPDF(url: url)
            } catch { self.error = error.toolboxMessage }
        }
    }
}

private struct RainPDF: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct RainSlideViewer: View {
    let api: RainAPI
    let course: RainCourse
    let lesson: RainLesson
    @State private var replay = false
    @State private var exportJob: Task<Void,Never>?
    @State private var urls: [URL] = []
    @State private var error: String?
    @State private var pdf: RainPDF?
    @State private var progress: Int?

    var body: some View {
        Group {
            if let error, urls.isEmpty {
                ContentUnavailableView {
                    Label("课件加载失败", systemImage: "doc.badge.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { Task { await load() } }.buttonStyle(.borderedProminent)
                }
            } else if urls.isEmpty {
                ProgressView("正在读取课件")
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        Text("共 \(urls.count) 页" + (replay ? " · 当前为课堂回放截图" : ""))
                            .font(.footnote).foregroundStyle(.secondary)
                        ForEach(Array(urls.enumerated()), id: \.offset) { page, url in
                            RainSlideImage(api: api, url: url, page: page + 1)
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle(lesson.title.isEmpty ? "课件预览" : lesson.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !urls.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    if let progress {
                        Text("\(progress)/\(urls.count)").font(.footnote)
                    } else {
                        Button("导出 PDF") { exportJob = Task { await export() } }
                    }
                }
            }
        }
        .sheet(item: $pdf) { item in ShareSheet(url: item.url) }
        .alert("PDF 导出失败", isPresented: Binding(
            get: { error != nil && !urls.isEmpty },
            set: { if !$0 { error = nil } }
        )) {
            Button("好", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .task { if urls.isEmpty { await load() } }
        .onDisappear { exportJob?.cancel() }
    }

    private func load() async {
        error = nil
        do {
            let slides = try await api.slides(lesson)
            urls = slides.urls
            replay = slides.replay
        } catch {
            if !Task.isCancelled { self.error = error.toolboxMessage }
        }
    }

    private func export() async {
        guard progress == nil else { return }
        progress = 0
        defer { progress = nil }
        do {
            let url = try await RainExport.export(api: api, course: course, lesson: lesson, urls: urls) { progress = $0 }
            pdf = RainPDF(url: url)
        } catch {
            if !Task.isCancelled { self.error = error.toolboxMessage }
        }
    }
}

struct RainSlideImage: View {
    let api: RainAPI
    let url: URL
    let page: Int
    var showPage = true
    @State private var image: UIImage?
    @State private var failed = false
    @State private var reload = 0

    var body: some View {
        VStack(spacing: 8) {
            if showPage { Text("第 \(page) 页").font(.caption).foregroundStyle(.secondary) }
            if let image {
                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel("课件第 \(page) 页")
            } else if failed {
                Button("重新加载本页") { reload += 1 }.padding()
            } else {
                ProgressView().frame(minHeight: 100)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: reload) {
            failed = false
            do {
                let data = try await api.image(at: url)
                image = UIImage(data: data)
                failed = image == nil
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

