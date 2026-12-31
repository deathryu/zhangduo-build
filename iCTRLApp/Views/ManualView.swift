import SwiftUI
import WebKit

/// 使用说明页。
///
/// 优先读本机 Runner 的 `GET /manual?format=html`：那是最新生成的那一份，和这台
/// 设备实际能做什么永远一致。Runner 没在跑时退回包内 `Manual.md` 的纯文本——
/// 内容会旧一点，但"打不开说明书"这件事不该发生。
struct ManualView: View {
    @EnvironmentObject var appState: AppState

    @State private var offlineText: String?
    @State private var triedLive = false

    private var liveURL: URL? {
        URL(string: "http://\(appState.serverAddress)/manual?format=html")
    }

    var body: some View {
        Group {
            if let offline = offlineText {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        offlineBanner
                        Text(offline)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(16)
                }
            } else if let url = liveURL {
                ManualWebView(url: url, onFailure: { loadOffline() })
            } else {
                ProgressView()
            }
        }
        .navigationTitle("使用说明")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    offlineText = nil
                    triedLive = true
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
    }

    private var offlineBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Runner 没有响应，显示的是包内离线版", systemImage: "wifi.slash")
                .font(.footnote)
                .foregroundColor(.orange)
            Text("版本可能比设备上的旧。启动 Runner 后点右上角刷新，就能拿到实时生成的那一份。")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12))
        .cornerRadius(8)
    }

    private func loadOffline() {
        guard let url = Bundle.main.url(forResource: "Manual", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            offlineText = "包内没有 Manual.md。用 Safari 打开 http://\(appState.serverAddress)/manual 试试。"
            return
        }
        offlineText = text
    }
}

/// WKWebView 的最小包装：加载失败就交回 SwiftUI 走离线路径。
struct ManualWebView: UIViewRepresentable {
    let url: URL
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFailure: onFailure) }

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let onFailure: () -> Void
        private var failed = false

        init(onFailure: @escaping () -> Void) { self.onFailure = onFailure }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failOnce()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failOnce()
        }

        private func failOnce() {
            guard !failed else { return }
            failed = true
            DispatchQueue.main.async { self.onFailure() }
        }
    }
}
