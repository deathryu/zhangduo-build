import SwiftUI
import WebKit

/// 使用说明页。
///
/// 三处来源按顺序探，谁先给出正文用谁：
///   1. Runner（127.0.0.1:8210）的 `GET /manual?format=html` —— 实时，而且带 Runner
///      才有的脚本白名单与配置键，是最完整的一份；
///   2. 主 App 自己的 `GET /manual?format=html` —— 8210 没起时仍然是实时版；
///   3. 包内 `Manual.md` 纯文本 —— 两个服务都没起也不能没有说明书。
///
/// 这两个端口互相独立：8201 没启动不影响第 1 档，8210 没启动也不影响第 2 档。
/// 顶部那行写清楚正文到底来自哪一档，别让人以为看的是 Runner 的版本。
struct ManualView: View {
    @EnvironmentObject var appState: AppState
    /// Runner 的端口，默认 8210；用户改过就按改过的来。
    @AppStorage("runnerPort") private var runnerPort = 8210

    @State private var html: String?
    @State private var offlineText: String?
    @State private var sourceLabel: String?
    @State private var hint: String?
    @State private var loading = false

    private var runnerHost: String { "127.0.0.1:\(runnerPort)" }
    private var appHost: String { "127.0.0.1:\(appState.serverPort)" }

    var body: some View {
        Group {
            if let html = html {
                VStack(spacing: 0) {
                    sourceBar
                    ManualHTMLView(html: html)
                }
            } else if let offline = offlineText {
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
            } else {
                VStack(spacing: 12) {
                    if loading { ProgressView() }
                    Text(loading ? "正在读说明书…" : "还没有内容，点右上角刷新。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("使用说明")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(loading)
            }
        }
        .task { await load() }
    }

    private var sourceBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.text")
                .font(.caption2)
            Text("来源：\(sourceLabel ?? "实时生成")")
                .font(.caption2)
            Spacer()
        }
        .foregroundColor(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.08))
    }

    private var offlineBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("两个服务都没响应，显示的是包内离线版", systemImage: "wifi.slash")
                .font(.footnote)
                .foregroundColor(.orange)
            Text(hint ?? "版本可能比设备上的旧。把 Runner 或主 App 服务起来后点右上角刷新，就能拿到实时生成的那一份。")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12))
        .cornerRadius(8)
    }

    /// 依次试 Runner → 主 App → 包内。每一档只给 2 秒：卡着不动比直接退到
    /// 离线版更糟，反正离线版永远是最后兜底。
    private func load() async {
        loading = true
        defer { loading = false }

        let candidates: [(label: String, host: String)] = [
            ("Runner 实时（\(runnerHost)）", runnerHost),
            ("主 App 实时（\(appHost)）", appHost),
        ]
        for candidate in candidates {
            if let text = await fetchManual(host: candidate.host) {
                html = text
                offlineText = nil
                sourceLabel = candidate.label
                hint = nil
                return
            }
        }

        html = nil
        sourceLabel = nil
        hint = "Runner（\(runnerHost)）和主 App 服务（\(appHost)）都没响应。"
        loadOffline()
    }

    private func fetchManual(host: String) async -> String? {
        guard let url = URL(string: "http://\(host)/manual?format=html") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8),
              text.count > 200 else { return nil }
        return text
    }

    private func loadOffline() {
        guard let url = Bundle.main.url(forResource: "Manual", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            offlineText = "包内也没有 Manual.md。把 Runner 起起来，用 Safari 打开 http://\(runnerHost)/manual 试试。"
            return
        }
        offlineText = text
    }
}

/// 把已经取到的 HTML 交给 WKWebView。故意不走 URL 加载：取正文这一步在 SwiftUI
/// 里做完，失败能立刻换下一个来源，不用等 WebKit 的导航失败回调。
struct ManualHTMLView: UIViewRepresentable {
    let html: String

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        context.coordinator.loaded = html
        view.loadHTMLString(html, baseURL: nil)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        guard context.coordinator.loaded != html else { return }
        context.coordinator.loaded = html
        uiView.loadHTMLString(html, baseURL: nil)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var loaded: String?
    }
}
