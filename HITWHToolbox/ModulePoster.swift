import SwiftUI
import CoreImage.CIFilterBuiltins

struct ModuleSharing: ViewModifier {
    let module: Module
    @State private var sharing = false
    func body(content: Content) -> some View {
        if [.teachers, .courses, .life, .groups, .majors, .manual, .mayuan, .labs, .rainClassroom, .video, .clubs].contains(module) {
            content.toolbar {
                ToolbarItem(placement: .secondaryAction) {
                    Button("分享推荐海报", systemImage: "square.and.arrow.up") { sharing = true }
                }
            }.sheet(isPresented: $sharing) { ModulePoster(module: module) }
        } else { content }
    }
}

private struct ModulePoster: View {
    let module: Module
    @Environment(\.dismiss) private var dismiss
    @State private var poster: UIImage?
    private static let download = "https://github.com/yiqun07/hawei-toolbox-ios/releases"
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let poster {
                    let preview = Image(uiImage: poster)
                    preview.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 18))
                    ShareLink(item: preview, preview: SharePreview("哈威工具箱 · " + module.card.title, image: preview)) {
                        Label("分享或保存海报", systemImage: "square.and.arrow.up")
                    }.buttonStyle(.borderedProminent)
                } else {
                    ShareLink("分享 iOS 下载链接", item: URL(string: Self.download)!)
                }
            }.padding()
            .navigationTitle("推荐给同学").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                }
            }
            .onAppear { render() }
        }
    }

    @MainActor private func render() {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(Self.download.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 10, y: 10)),
              let code = CIContext().createCGImage(output, from: output.extent) else { return }
        let card = module.card
        let content = VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("哈威工具箱").font(.headline)
                Spacer()
                Text("iOS  ·  " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")).font(.system(.caption, design: .monospaced))
            }
            Spacer()
            HomeCardIcon(module: module, size: 74)
            Text(card.title).font(.system(size: 32, weight: .bold)).padding(.top, 20)
            Text(card.detail).font(.body).opacity(0.85).padding(.top, 8)
            Spacer()
            HStack {
                VStack(alignment: .leading, spacing: 8) {
                    Text("扫码查看 iOS 版").font(.headline)
                    Text("GitHub Releases").font(.caption)
                    Text("需自行签名安装").font(.caption)
                }
                Spacer()
                Image(decorative: code, scale: 1).resizable().interpolation(.none)
                    .frame(width: 110, height: 110).padding(14).background(.white, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(28).frame(width: 350, height: 500).foregroundStyle(.white)
        .background(LinearGradient(colors: [Color(red: 0.055, green: 0.108, blue: 0.24), card.color.opacity(0.65)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing).background(.black))
        .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, .large)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 3
        poster = renderer.uiImage
    }
}
