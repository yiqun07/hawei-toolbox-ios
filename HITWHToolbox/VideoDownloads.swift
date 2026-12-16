import SwiftUI
import AVKit
import MediaToolbox
import Photos
import UserNotifications

private enum VideoIssue: LocalizedError {
    case message(String)
    var errorDescription: String? { switch self { case .message(let s): s } }
}

struct PublicClip: Codable {
    let title: String
    let video: URL
    let audio: URL?
    let referer: URL
}

enum ClipSource {
    static func supported(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased(), url.scheme == "https" || url.scheme == "http" else { return false }
        return ["bilibili.com","b23.tv","bili2233.cn","douyin.com","iesdouyin.com","kuaishou.com","gifshow.com","chenzhongtech.com","kwai.com"].contains { h == $0 || h.hasSuffix("." + $0) }
    }
    static func link(_ input: String) throws -> URL {
        if let match = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue).matches(in: input, range: NSRange(input.startIndex..., in: input)).first(where: { $0.url.map(supported) == true }), let url = match.url { return url }
        if let r = input.range(of: #"\bBV[0-9A-Za-z]{10}\b"#, options: .regularExpression) { return URL(string: "https://www.bilibili.com/video/" + input[r])! }
        throw VideoIssue.message("请粘贴抖音、快手或 B 站的公开视频分享链接。")
    }
    static func request(_ url: URL, _ ref: URL) -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.setValue(ref.absoluteString, forHTTPHeaderField: "Referer")
        r.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        return r
    }
    private static func object(in html: String, marker: String) throws -> RainJSON {
        guard let mark = html.range(of: marker), let start = html[mark.upperBound...].firstIndex(of: "{") else { throw VideoIssue.message("分享页没有返回公开视频，请检查作品是否可访问。") }
        var depth = 0, quote = false, escape = false
        for i in html[start...].indices {
            let c = html[i]
            if escape { escape = false; continue }
            if quote && c == "\\" { escape = true; continue }
            if c == "\"" { quote.toggle(); continue }
            if !quote {
                if c == "{" { depth += 1 }
                if c == "}" {
                    depth -= 1
                    if depth == 0 { return try JSONSerialization.jsonObject(with: Data(html[start...i].utf8)) as? RainJSON ?? [:] }
                }
            }
        }
        throw RainError.response
    }
    private static func firstObject(_ obj: Any, with key: String) -> RainJSON? {
        if let dict = obj as? RainJSON {
            if dict[key] != nil { return dict }
            for value in dict.values { if let found = firstObject(value, with: key) { return found } }
        } else if let rows = obj as? [Any] {
            for row in rows { if let found = firstObject(row, with: key) { return found } }
        }
        return nil
    }
    static func resolve(_ input: String) async throws -> PublicClip {
        let url = try link(input)
        let (raw, response) = try await URLSession.shared.data(for: request(url, url))
        guard let final = response.url, supported(final) else { throw RainError.response }
        let host = final.host ?? ""
        if host.hasSuffix("bilibili.com") { return try await bili(final) }
        var html = String(decoding: raw, as: UTF8.self)
        if host.hasSuffix("douyin.com") {
            if !html.contains("window._ROUTER_DATA"), let id = final.pathComponents.last(where: { !$0.isEmpty && $0.allSatisfy(\.isNumber) }) {
                let share = URL(string: "https://www.iesdouyin.com/share/video/" + id + "/")!
                html = String(decoding: try await URLSession.shared.data(for: request(share, final)).0, as: UTF8.self)
            }
            let root = try object(in: html, marker: "window._ROUTER_DATA")
            let item = firstObject(root, with: "item_list")?.rows("item_list").first ?? [:]
            let addresses = item.object("video").object("play_addr")["url_list"] as? [String]
            guard (item["images"] as? [Any] ?? []).isEmpty, let str = addresses?.first, let media = URL(string: str) else { throw VideoIssue.message("此分享页没有可下载的视频。") }
            return PublicClip(title: item.text("desc"), video: media, audio: nil, referer: final)
        }
        let photo = firstObject(try object(in: html, marker: "window.INIT_STATE"), with: "manifest") ?? [:]
        let manifest = photo["manifest"] as? RainJSON ?? (try? JSONSerialization.jsonObject(with: Data(photo.text("manifest").utf8)) as? RainJSON) ?? [:]
        let tracks = manifest.rows("adaptationSet").flatMap { $0.rows("representation") }.sorted { ($0["height"] as? Int ?? 0) > ($1["height"] as? Int ?? 0) }
        guard let url = tracks.compactMap({ URL(string: $0.text("url")) }).first(where: { $0.host != nil }) else { throw VideoIssue.message("快手没有返回可下载的视频流。") }
        return PublicClip(title: photo.text("caption"), video: url, audio: nil, referer: final)
    }
    static func bili(_ page: URL, preferMerged: Bool = false) async throws -> PublicClip {
        func api(_ path: String, _ fields: [String:String]) async throws -> RainJSON {
            var c = URLComponents(string: "https://api.bilibili.com" + path)!
            c.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
            let bytes = try await URLSession.shared.data(for: request(c.url!, page)).0
            let json = try JSONSerialization.jsonObject(with: bytes) as? RainJSON ?? [:]
            guard json.text("code") == "0" else { throw VideoIssue.message(json.text("message")) }
            return json.object("data")
        }
        guard let id = page.pathComponents.first(where: { $0.hasPrefix("BV") || $0.hasPrefix("av") }) else { throw RainError.response }
        let meta = try await api("/x/web-interface/view", id.hasPrefix("BV") ? ["bvid":id] : ["aid":String(id.dropFirst(2))])
        guard meta.object("rights").text("pay") != "1" else { throw VideoIssue.message("只支持普通公开视频。") }
        let part = Int(URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "p" })?.value ?? "1") ?? 1
        let pages = meta.rows("pages")
        guard part > 0, part <= pages.count else { throw RainError.response }
        let fields = ["bvid":meta.text("bvid"),"cid":pages[part-1].text("cid"),"qn":"80"]
        let data = preferMerged ? [:] : try await api("/x/player/playurl", fields.merging(["fnval":"4048"]) { $1 })
        let dash = data.object("dash")
        let video = dash.rows("video").filter { $0.text("codecid") == "7" && (Int($0.text("height")) ?? 0) <= 1080 }.max { (Int($0.text("bandwidth")) ?? 0) < (Int($1.text("bandwidth")) ?? 0) }
        func media(_ row: RainJSON?) -> URL? {
            guard let row, let str = [row.text("baseUrl"), row.text("base_url")].first(where: { !$0.isEmpty }) else { return nil }
            return URL(string: str)
        }
        if let v = media(video), let a = media(dash.rows("audio").first) { return PublicClip(title: meta.text("title"), video: v, audio: a, referer: page) }
        let standard = try await api("/x/player/playurl", fields.merging(["fnval":"0","qn":"64"]) { _, new in new })
        guard let str = standard.rows("durl").first?.text("url"), let v = URL(string: str) else { throw RainError.response }
        return PublicClip(title: meta.text("title"), video: v, audio: nil, referer: page)
    }
}

private final class ClipNetworkTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let identifier = (Bundle.main.bundleIdentifier ?? "hitwh") + ".video-downloads"
    private let lock = NSLock()
    private var waiters: [String:CheckedContinuation<Void, Error>] = [:]
    private let progress: @Sendable (Double) -> Void
    let finished: @Sendable () -> Void
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.httpShouldSetCookies = false
        config.sessionSendsLaunchEvents = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()
    init(progress: @escaping @Sendable (Double) -> Void, finished: @escaping @Sendable () -> Void) {
        self.progress = progress
        self.finished = finished
    }
    func reconnect() { _ = session }
    func fetch(_ request: URLRequest, jobID: UUID, name: String) async throws -> URL {
        let token = jobID.uuidString + "/" + name
        let target = ClipJob.base.appending(path: token)
        let tasks = await session.allTasks
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void,Error>) in
            lock.withLock {
                if FileManager.default.fileExists(atPath: target.path) { waiter.resume(); return }
                waiters[token] = waiter
                if tasks.contains(where: { $0.taskDescription == token && $0.state == .running }) { return }
                let task = session.downloadTask(with: request)
                task.taskDescription = token
                task.resume()
            }
        }
        return target
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let token = downloadTask.taskDescription else { return }
        let parts = token.split(separator: "/")
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil, ["video.mp4","audio.m4a","compatible.mp4"].contains(String(parts[1])) else { return }
        lock.withLock {
            let waiter = waiters.removeValue(forKey: token)
            do {
                guard let http = downloadTask.response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw RainError.response }
                let target = ClipJob.base.appending(path: token)
                if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.moveItem(at: location, to: target) }
                waiter?.resume()
            } catch { waiter?.resume(throwing: error) }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, let token = task.taskDescription {
            lock.withLock { waiters.removeValue(forKey: token) }?.resume(throwing: error)
        }
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) { finished() }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }
}

private struct ClipJob: Codable {
    let id: UUID
    let clip: PublicClip
    static let base = URL.applicationSupportDirectory.appending(path: "VideoTransfers", directoryHint: .isDirectory)
    var directory: URL { Self.base.appending(path: id.uuidString, directoryHint: .isDirectory) }
    var output: URL {
        let title = clip.title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: " ")
        return CampusFiles.folder.appending(path: String(title.prefix(38)) + "-" + id.uuidString + ".mp4")
    }
    static let manifest = base.appending(path: "active.json")
    static func restored() -> ClipJob? {
        guard let bytes = try? Data(contentsOf: manifest) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: bytes)
    }
    func save() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.manifest, options: .atomic)
    }
}

@MainActor
final class ClipTransfer: ObservableObject {
    static let shared = ClipTransfer()
    @Published var busy = false
    @Published var status = ""
    @Published var output: URL?
    @Published var fraction: Double = 0
    private var backgroundCompletion: (() -> Void)?
    private lazy var downloads = ClipNetworkTransfer(progress: { [weak self] fraction in
        Task { @MainActor in self?.updateProgress(fraction) }
    }, finished: { [weak self] in
        Task { @MainActor in self?.finishBackgroundEvents() }
    })
    private var progressNotice: (id: String, milestone: Int)?
    private func updateProgress(_ value: Double) {
        guard busy else { return }
        fraction = min(1, max(0, value))
        let milestone = Int(fraction * 4)
        guard var notice = progressNotice, milestone > notice.milestone, milestone < 4,
              UIApplication.shared.applicationState == .background else { return }
        notice.milestone = milestone
        progressNotice = notice
        let content = UNMutableNotificationContent()
        content.title = status
        content.body = "当前文件已下载 \(milestone * 25)%"
        content.interruptionLevel = .passive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
    }
    private func finishBackgroundEvents() {
        backgroundCompletion?()
        backgroundCompletion = nil
    }
    func handleBackgroundEvents(_ identifier: String, completion: @escaping () -> Void) {
        guard identifier == ClipNetworkTransfer.identifier else { completion(); return }
        backgroundCompletion = completion
        restore()
        downloads.reconnect()
    }
    func restore() {
        guard !busy, let job = ClipJob.restored() else { return }
        busy = true
        Task { await run(job) }
    }
    func start(_ input: String) {
        guard !busy else { return }
        busy = true; output = nil; status = "正在解析分享链接"
        Task {
            do {
                let job = ClipJob(id: UUID(), clip: try await ClipSource.resolve(input))
                try job.save()
                await run(job)
            } catch { busy = false; status = error.toolboxMessage }
        }
    }
    private func run(_ job: ClipJob) async {
        let files = FileManager.default
        var background: UIBackgroundTaskIdentifier = .invalid
        background = UIApplication.shared.beginBackgroundTask(withName: "保存视频") {
            if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
        }
        defer {
            if let progressNotice {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [progressNotice.id])
            }
            progressNotice = nil
            busy = false
            try? files.removeItem(at: ClipJob.manifest)
            try? files.removeItem(at: job.directory)
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
        let clip = job.clip
        @MainActor func fetch(_ url: URL, name: String) async throws -> URL {
            guard ["https","http"].contains(url.scheme) else { throw RainError.response }
            progressNotice = (job.id.uuidString + ".progress", 0)
            fraction = 0
            return try await downloads.fetch(ClipSource.request(url, clip.referer), jobID: job.id, name: name)
        }
        do {
            if !files.fileExists(atPath: job.output.path) {
                status = "正在下载视频"
                var result = try await fetch(clip.video, name: "video.mp4")
                if let audio = clip.audio {
                    do {
                        status = "正在下载音轨"
                        let sound = try await fetch(audio, name: "audio.m4a")
                        status = "正在合并音视频"
                        let merged = job.directory.appending(path: "merged.mp4")
                        if files.fileExists(atPath: merged.path) { try files.removeItem(at: merged) }
                        try await merge(video: result, sound: sound, to: merged)
                        result = merged
                    } catch {
                        status = "正在下载兼容格式"
                        let fallback = try await ClipSource.bili(clip.referer, preferMerged: true)
                        result = try await fetch(fallback.video, name: "compatible.mp4")
                    }
                }
                guard try await AVURLAsset(url: result).load(.isPlayable) else { throw VideoIssue.message("文件无法播放。") }
                try files.createDirectory(at: CampusFiles.folder, withIntermediateDirectories: true)
                try files.moveItem(at: result, to: job.output)
            }
            output = job.output
            status = "已保存到下载管理"
            if UIApplication.shared.applicationState != .active {
                let content = UNMutableNotificationContent()
                content.title = "视频下载完成"; content.body = job.output.lastPathComponent
                content.userInfo = ["clipFilename": job.output.lastPathComponent]
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: job.id.uuidString, content: content, trigger: nil))
            }
        } catch { status = error.toolboxMessage }
    }
    private func merge(video: URL, sound: URL, to result: URL) async throws {
        let composition = AVMutableComposition()
        for (url,type) in [(video, AVMediaType.video),(sound, AVMediaType.audio)] {
            let asset = AVURLAsset(url: url)
            guard let src = try await asset.loadTracks(withMediaType: type).first, let dest = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw RainError.response }
            try dest.insertTimeRange(try await src.load(.timeRange), of: src, at: .zero)
            if type == .video { dest.preferredTransform = try await src.load(.preferredTransform) }
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else { throw RainError.response }
        export.outputURL = result; export.outputFileType = .mp4
        await export.export()
        guard export.status == .completed else { throw export.error ?? RainError.response }
    }
}

struct VideoDownloads: View {
    @ObservedObject private var transfer = ClipTransfer.shared
    @State private var input = ""
    @State private var album = ""
    var body: some View {
        Form {
            Section("公开视频分享链接") {
                TextField("粘贴抖音、快手或 B 站分享内容", text: $input, axis: .vertical)
                Button("清空") { input = "" }
                Button("解析并下载") {
                    album = ""
                    transfer.start(input)
                    Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) }
                }.disabled(input.isEmpty || transfer.busy)
            }
            if transfer.busy { ProgressView(value: transfer.fraction).accessibilityLabel("当前文件下载进度") }
            if !transfer.status.isEmpty { Text(transfer.status) }
            if let file = transfer.output {
                NavigationLink("打开视频") { LocalClipPlayer(files: [file], initial: file) }
                Button("保存到相册") {
                    Task {
                        do { try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file) }; album = "已保存到相册" }
                        catch { album = error.toolboxMessage }
                    }
                }
                if !album.isEmpty { Text(album) }
            }
            NavigationLink("下载管理") { CampusDownloads() }
        }.navigationTitle("视频下载")
    }
}

struct LocalClipPlayer: View {
    let files: [URL]
    @State private var index: Int
    @State private var player: AVPlayer
    @State private var rate: Float = 1
    init(files: [URL], initial: URL) {
        self.files = files
        _index = State(initialValue: files.firstIndex(of: initial) ?? 0)
        _player = State(initialValue: AVPlayer(url: initial))
    }
    @State private var controlsVisible = true
    @State private var hideControls: Task<Void, Never>?
    @State private var elapsed = 0.0
    @State private var duration = 0.0
    @State private var seeking = false
    @State private var playing = false
    private func showControls() {
        controlsVisible = true
        hideControls?.cancel()
        hideControls = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled && !seeking && player.rate != 0 { controlsVisible = false }
        }
    }
    private func rotate(_ orientation: UIInterfaceOrientationMask) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: orientation)) { _ in }
    }
    @ViewBuilder private func actions(landscape: Bool) -> some View {
        HStack {
            Button("上一个", systemImage: "backward.end.fill") { index -= 1; showControls() }.disabled(index == 0)
            if landscape {
                Button(playing ? "暂停" : "播放", systemImage: playing ? "pause.fill" : "play.fill") {
                    if player.rate == 0 { player.playImmediately(atRate: rate) } else { player.pause() }
                    playing = player.rate != 0; showControls()
                }
            }
            Menu("\(rate.formatted())×") {
                ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { value in
                    Button("\(value.formatted())×") { rate = value; player.playImmediately(atRate: value); showControls() }
                }
            }
            Button("下一个", systemImage: "forward.end.fill") { index += 1; showControls() }.disabled(index + 1 >= files.count)
            ShareLink(item: files[index])
            Button(landscape ? "竖屏" : "横屏", systemImage: "rotate.right") { rotate(landscape ? .portrait : .landscape) }
        }.labelStyle(.iconOnly).buttonStyle(.borderless)
    }
    private func timeLabel(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            Group {
                if landscape {
                    ZStack(alignment: .bottom) {
                        PlayerCanvas(player: player)
                            .contentShape(Rectangle())
                            .onTapGesture { if controlsVisible { controlsVisible = false } else { showControls() } }
                        if controlsVisible {
                            VStack {
                                actions(landscape: true)
                                HStack {
                                    Text(timeLabel(elapsed))
                                    Slider(value: $elapsed, in: 0...max(1, duration)) { editing in
                                        seeking = editing
                                        if !editing { player.seek(to: CMTime(seconds: elapsed, preferredTimescale: 600)) }
                                        showControls()
                                    }.disabled(duration <= 0)
                                    Text(timeLabel(duration))
                                }.font(.caption.monospacedDigit())
                            }
                            .foregroundStyle(.white).tint(.white).padding()
                            .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
                        }
                    }
                    .background(Color.black).ignoresSafeArea()
                    .statusBarHidden().persistentSystemOverlays(.hidden)
                } else {
                    VStack { ClipSurface(player: player); actions(landscape: false).padding() }
                }
            }
            .toolbar(landscape ? .hidden : .visible, for: .navigationBar)
            .toolbar(landscape ? .hidden : .automatic, for: .tabBar)
            .onChange(of: landscape, initial: true) { _, wide in if wide { showControls() } }
        }
        .navigationTitle(files[index].deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: index) {
            let item = AVPlayerItem(url: files[index])
            player.replaceCurrentItem(with: item)
            elapsed = 0; duration = 0
            player.playImmediately(atRate: rate)
            if let tracks = try? await item.asset.loadTracks(withMediaType: .audio), let track = tracks.first, !Task.isCancelled {
                item.audioMix = ClipAudio.mix(track)
            }
            while !Task.isCancelled {
                let length = item.duration.seconds, position = player.currentTime().seconds
                duration = length.isFinite && length > 0 ? length : 0
                if !seeking { elapsed = position.isFinite ? max(0, min(position, duration)) : 0 }
                playing = player.rate != 0
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
        .onDisappear { hideControls?.cancel(); player.pause() }
    }
}
private struct PlayerCanvas: UIViewRepresentable {
    final class Canvas: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    let player: AVPlayer
    func makeUIView(context: Context) -> Canvas {
        let view = Canvas()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }
    func updateUIView(_ view: Canvas, context: Context) { view.playerLayer.player = player }
}
private struct ClipSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController { let vc = AVPlayerViewController(); vc.player = player; return vc }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}
}

private enum ClipAudio {
    static func mix(_ track: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(version: 0, clientInfo: nil, init: { _, _, storage in
            let floating = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
            floating.initialize(to: false)
            storage.pointee = UnsafeMutableRawPointer(floating)
        }, finalize: { tap in
            let flag = MTAudioProcessingTapGetStorage(tap).assumingMemoryBound(to: Bool.self)
            flag.deinitialize(count: 1); flag.deallocate()
        }, prepare: { tap, _, format in
            let f = format.pointee
            MTAudioProcessingTapGetStorage(tap).assumingMemoryBound(to: Bool.self).pointee =
                f.mFormatID == kAudioFormatLinearPCM && f.mBitsPerChannel == 32 && f.mFormatFlags & kAudioFormatFlagIsFloat != 0
        }, unprepare: { _ in }, process: { tap, requested, _, buffers, frames, flags in
            guard MTAudioProcessingTapGetSourceAudio(tap, requested, buffers, flags, nil, frames) == noErr,
                  MTAudioProcessingTapGetStorage(tap).assumingMemoryBound(to: Bool.self).pointee else { return }
            for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let count = min(Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride, frames.pointee * Int(buffer.mNumberChannels))
                for i in 0..<count { data[i] = min(1, max(-1, data[i] * 1.5848932)) }
            }
        })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(nil, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr, let tap else { return nil }
        let input = AVMutableAudioMixInputParameters(track: track)
        input.audioTapProcessor = tap
        let mix = AVMutableAudioMix(); mix.inputParameters = [input]; return mix
    }
}

@MainActor
final class ClipNotificationRoute: ObservableObject {
    struct File: Identifiable { let url: URL; var id: URL { url } }
    static let shared = ClipNotificationRoute()
    @Published var opened: File?
    func open(_ name: String) {
        guard !name.isEmpty, name == (name as NSString).lastPathComponent, name.lowercased().hasSuffix(".mp4") else { return }
        let url = CampusFiles.folder.appending(path: name)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        opened = File(url: url)
    }
}

final class VideoAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        ClipTransfer.shared.handleBackgroundEvents(identifier, completion: completionHandler)
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let request = notification.request
        guard request.identifier == "rain.preview" || request.identifier.hasPrefix("rain.deadline.") else {
            completionHandler([])
            return
        }
        completionHandler(request.content.sound == nil ? [.list, .banner] : [.list, .banner, .sound])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let name = response.notification.request.content.userInfo["clipFilename"] as? String
        Task { @MainActor in
            if let name { ClipNotificationRoute.shared.open(name) }
            completionHandler()
        }
    }
}
