import SwiftUI
import WebKit

enum CampusFiles {
    static var folder: URL { URL.documentsDirectory.appending(path: "工具箱下载", directoryHint: .isDirectory) }
    // Older versions used the same folder for videos and browser downloads.
    static var legacyFolder: URL { URL.documentsDirectory.appending(path: "哈小工下载", directoryHint: .isDirectory) }
    static func archive(_ files: [URL], name: String) throws -> URL {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let input = directory.appending(path: name, directoryHint: .isDirectory)
        try manager.createDirectory(at: input, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: input) }
        for (index, file) in files.enumerated() {
            var target = input.appending(path: file.lastPathComponent)
            if manager.fileExists(atPath: target.path) {
                target = input.appending(path: "\(index + 1)-" + file.lastPathComponent)
            }
            try manager.copyItem(at: file, to: target)
        }
        var coordinationError: NSError?
        var archiveError: Error?
        let output = directory.appending(path: name + ".zip")
        NSFileCoordinator().coordinate(readingItemAt: input, options: .forUploading, error: &coordinationError) { archive in
            do { try manager.copyItem(at: archive, to: output) }
            catch { archiveError = error }
        }
        if let error = coordinationError { throw error }
        if let error = archiveError { throw error }
        return output
    }

}

@MainActor
private final class CampusWebSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let start: URL
    @Published var busy = true
    @Published var back = false
    @Published var status: String?
    @Published private(set) var behaviorSiteFailed = false
    private var isBehaviorSite: Bool { start.host == "2ketang.hitwh.edu.cn" }
    init(url: URL) {
        start = url
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: url))
    }

    func restart() {
        behaviorSiteFailed = false
        web.load(URLRequest(url: start))
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        busy = true
        status = nil
        behaviorSiteFailed = false
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { busy = false; back = webView.canGoBack }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        busy = false
        back = webView.canGoBack
        if (error as NSError).code != NSURLErrorCancelled {
            if isBehaviorSite { behaviorSiteFailed = true; return }
            status = "页面打开失败。请检查网络或校园网访问权限。"
            }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        busy = false
        if isBehaviorSite { behaviorSiteFailed = true; return }
        status = "网页已中断，请重新加载。"
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, ["https", "http"].contains(action.request.url?.scheme) {
            webView.load(action.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard let presenter = presenter(for: webView) else { completionHandler(false); return }
        let alert = UIAlertController(title: frame.request.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        presenter.present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard let presenter = presenter(for: webView) else { completionHandler(); return }
        let alert = UIAlertController(title: frame.request.url?.host, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        presenter.present(alert, animated: true)
    }

    private func presenter(for web: WKWebView) -> UIViewController? {
        var view = web.window?.rootViewController
        while let next = view?.presentedViewController { view = next }
        return view
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if let scheme = url.scheme?.lowercased(), !["http", "https", "about", "blob", "data", "file"].contains(scheme) {
            await UIApplication.shared.open(url)
            return .cancel
        }
        return action.shouldPerformDownload ? .download : .allow
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if isBehaviorSite, response.isForMainFrame, response.response.url?.host == start.host,
           let http = response.response as? HTTPURLResponse, (500...599).contains(http.statusCode) {
            behaviorSiteFailed = true
            busy = false
            return .cancel
        }
        return response.canShowMIMEType ? .allow : .download
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        do {
            try FileManager.default.createDirectory(at: CampusFiles.folder, withIntermediateDirectories: true)
            let name = String(URL(fileURLWithPath: suggestedFilename.replacingOccurrences(of: "UTF-8''", with: "").removingPercentEncoding ?? suggestedFilename).lastPathComponent.prefix(180))
            guard !name.isEmpty, name != ".", name != ".." else { return nil }
            let target = CampusFiles.folder.appending(path: name)
            return FileManager.default.fileExists(atPath: target.path)
                ? CampusFiles.folder.appending(path: UUID().uuidString + "-" + name) : target
        } catch { status = error.toolboxMessage; return nil }
    }
    func downloadDidFinish(_ download: WKDownload) { status = "已保存，可在下载管理中查看。"
        }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { status = "下载失败。\(error.toolboxMessage)" }

}

private struct CampusWebSurface: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct CampusBrowser: View {
    let title: String
    @StateObject private var session: CampusWebSession

    init(title: String, url: URL) {
        self.title = title
        _session = StateObject(wrappedValue: CampusWebSession(url: url))
    }

    var body: some View {
        VStack(spacing: 0) {
            if session.busy { ProgressView().frame(maxWidth: .infinity) }
            if let message = session.status {
                Text(message).font(.footnote).padding(8).frame(maxWidth: .infinity).background(.thinMaterial)
            }
            CampusWebSurface(web: session.web)
                .overlay {
                    if session.behaviorSiteFailed {
                        ContentUnavailableView {
                            Label("学校查分网站暂时无法打开", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text("请确认已连接校园网，再重试。返回上一页仍可查看和添加本机记录。")
                        } actions: {
                            Button("重试") { session.restart() }.buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.background)
                    }
                }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("网页选项", systemImage: "ellipsis.circle") {
                Button("网页后退", systemImage: "chevron.left") { session.web.goBack() }.disabled(!session.back)
                Button("刷新", systemImage: "arrow.clockwise") {
                    if session.web.url == nil { session.web.load(URLRequest(url: session.start)) } else { session.web.reload() }
                }
                Button("重新打开入口") { session.restart() }
            }
        }
    }
}

struct CampusDownloads: View {
    @State private var files: [URL] = []
    @State private var selection: Set<URL> = []
    @State private var selecting = false
    @State private var confirm = false
    @State private var error: String?
    @State private var share: URL?
    @State private var working = false
    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red) }
            if files.isEmpty { ContentUnavailableView("暂无下载", systemImage: "arrow.down.circle") }
            ForEach(files, id: \.self) { file in
                if selecting {
                    Button {
                        if !selection.insert(file).inserted { selection.remove(file) }
                    } label: {
                        Label(file.lastPathComponent, systemImage: selection.contains(file) ? "checkmark.circle.fill" : "circle")
                    }
                } else if ["mp4","mov","m4v"].contains(file.pathExtension.lowercased()) {
                    NavigationLink(file.lastPathComponent) {
                        LocalClipPlayer(files: files.filter { ["mp4","mov","m4v"].contains($0.pathExtension.lowercased()) }, initial: file)
                    }
                } else {
                    ShareLink(item: file) { Text(file.lastPathComponent) }
                }
            }
        }
        .navigationTitle("下载管理")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(selecting ? "完成" : "批量选择") { selecting.toggle(); selection = [] }
            }
            if selecting {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button(selection.count == files.count ? "取消全选" : "全选") {
                        selection = selection.count == files.count ? [] : Set(files)
                    }
                    Spacer()
                    Button("转发") { package() }.disabled(selection.isEmpty || working)
                    Button("删除", role: .destructive) { confirm = true }.disabled(selection.isEmpty || working)
                }
            }
        }
        .confirmationDialog("删除选中的 \(selection.count) 个本机文件？删除后无法恢复。", isPresented: $confirm) {
            Button("删除文件", role: .destructive) {
                do {
                    for file in selection { try FileManager.default.removeItem(at: file) }
                    selection = []
                } catch { self.error = error.toolboxMessage }
                reload()
            }
        }
        .sheet(isPresented: Binding(get: { share != nil }, set: { if !$0 { share = nil } })) {
            if let share { FileShareSheet(url: share) }
        }
        .onAppear { reload() }
    }
    private func reload() {
        let downloads = (try? FileManager.default.contentsOfDirectory(at: CampusFiles.folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        let legacy = (try? FileManager.default.contentsOfDirectory(at: CampusFiles.legacyFolder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        files = (downloads + legacy + RainExport.downloads()).sorted {
            let a = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let b = try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (a ?? .distantPast) > (b ?? .distantPast)
        }
        selection.formIntersection(files)
    }
    private func package() {
        guard !selection.isEmpty else { return }
        if selection.count == 1 { share = selection.first; return }
        working = true
        defer { working = false }
        do {
            share = try CampusFiles.archive(Array(selection), name: "下载文件")
        } catch { self.error = error.toolboxMessage }
    }
}

private struct FileShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

