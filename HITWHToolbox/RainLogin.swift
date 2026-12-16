import SwiftUI
import WebKit

struct RainLogin: View {
    let api: RainAPI
    let signedIn: () -> Void
    let official: () -> Void
    @State private var phone = ""
    @State private var code = ""
    @State private var challenge: Action?
    @State private var busy = false
    @State private var message: String?
    @State private var sent = false
    @AppStorage("rain.sms.next") private var nextSend = 0.0
    @FocusState private var focused: Field?

    private enum Field { case phone, code }
    private enum Action: String, Identifiable {
        case send, login
        var id: Self { self }
    }
    private var validPhone: Bool {
        phone.count == 11 && phone.allSatisfy { $0.isASCII && $0.isNumber }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image("RainClassroom").resizable().scaledToFit().frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 15))
                Text("用手机号登录").font(.title.bold())
                VStack(spacing: 14) {
                    HStack {
                        Text("+86").foregroundStyle(.secondary)
                        Divider().frame(height: 22)
                        TextField("手机号", text: $phone)
                            .keyboardType(.numberPad).textContentType(.telephoneNumber)
                            .focused($focused, equals: .phone)
                            .onChange(of: phone) { _, new in
                                var numbers = new.filter { $0.isASCII && $0.isNumber }
                                if numbers.count == 13 && numbers.hasPrefix("86") { numbers.removeFirst(2) }
                                phone = String(numbers.prefix(11))
                                sent = false
                            }
                    }
                    Divider()
                    HStack {
                        TextField("短信验证码", text: $code)
                            .keyboardType(.numberPad).textContentType(.oneTimeCode)
                            .focused($focused, equals: .code)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let remaining = max(0, Int(ceil(nextSend - context.date.timeIntervalSince1970)))
                            Button(remaining > 0 ? "\(remaining) 秒后重发" : "发送验证码") {
                                focused = nil
                                challenge = .send
                            }
                            .disabled(!validPhone || remaining > 0)
                        }
                    }
                }
                .padding().background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                if let message { Text(message).font(.callout).foregroundStyle(sent ? Color.secondary : Color.red) }
                Button {
                    focused = nil
                    challenge = .login
                } label: {
                    if busy { ProgressView().frame(maxWidth: .infinity) }
                    else { Text("登录").frame(maxWidth: .infinity) }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!validPhone || code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Text("请使用长江雨课堂绑定的手机号。发送验证码和登录时均需完成安全验证。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("使用雨课堂官网登录", action: official)
            }.disabled(busy).padding(24).frame(maxWidth: 540)
        }
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .sheet(item: $challenge) { action in
            NavigationStack {
                RainCaptcha { ticket, random in
                    guard challenge == action, !busy else { return }
                    challenge = nil
                    guard !ticket.isEmpty && !random.isEmpty else { return }
                    busy = true
                    Task { await verify(action, ticket: ticket, random: random) }
                }
                .navigationTitle("安全验证").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("取消") { challenge = nil } }
            }
        }
    }

    private func verify(_ action: Action, ticket: String, random: String) async {
        defer { busy = false }
        sent = false
        message = nil
        do {
            let value = action == .login ? code.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            try await api.authenticate(phone: phone, code: value, ticket: ticket, random: random)
            if action == .send {
                nextSend = Date.now.timeIntervalSince1970 + 60
                message = "验证码已发送"
                sent = true
                focused = .code
            } else {
                code = ""
                signedIn()
            }
        } catch { message = error.toolboxMessage }
    }
}

private struct RainCaptcha: UIViewRepresentable {
    let completion: (String, String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "rainChallenge")
        let web = WKWebView(frame: .zero, configuration: config)
        web.loadHTMLString("""
        <!doctype html><html lang="zh"><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{color-scheme:light dark;font:-apple-system-body;text-align:center;padding:32px 12px}</style>
        <p id="hint">正在加载安全验证…</p>
        <script src="https://turing.captcha.qcloud.com/TCaptcha.js"></script>
        <script>
        const hint = document.getElementById('hint');
        try {
          const verify = new TencentCaptcha('2091064951', result => {
            const success = result && result.ret === 0;
            window.webkit.messageHandlers.rainChallenge.postMessage({
              ticket: success ? result.ticket : '', rand: success ? result.randstr : ''
            });
          });
          verify.show();
          hint.hidden = true;
        } catch (error) { hint.textContent = '安全验证未能加载，请取消后重试或使用官网登录。'; }
        </script></html>
        """, baseURL: RainAPI.origin.appendingPathComponent(""))
        return web
    }
    func updateUIView(_ webView: WKWebView, context: Context) {}
    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "rainChallenge")
        webView.stopLoading()
    }
    final class Coordinator: NSObject, WKScriptMessageHandler {
        let completion: (String, String) -> Void
        init(_ completion: @escaping (String, String) -> Void) { self.completion = completion }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let result = message.body as? [String:String] else { return }
            completion(result["ticket"] ?? "", result["rand"] ?? "")
        }
    }
}
