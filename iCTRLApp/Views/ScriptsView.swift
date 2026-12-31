import SwiftUI

/// 脚本清单页。
///
/// 数据来自 Runner 的 `GET /scripts`（仅 loopback）：装了什么、每条声明了哪几条路线、
/// 每条路线实测多快。App 和 Runner 是两个容器，App 读不到脚本目录，所以这一页
/// 没有本地缓存可言——拿不到就如实说拿不到，不显示上一次的旧清单。
struct ScriptsView: View {
    @EnvironmentObject var appState: AppState
    /// Runner 的端口，默认 8210；用户改过就按改过的来。
    @AppStorage("runnerPort") private var runnerPort = 8210

    @State private var rows: [[String: Any]] = []
    @State private var errorText: String?
    @State private var loading = false

    var body: some View {
        List {
            if let errorText = errorText {
                Section {
                    Label(errorText, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundColor(.orange)
                }
            }

            if rows.isEmpty && errorText == nil && !loading {
                Section {
                    Text("还没有跑过任何脚本。装一条或跑一次之后，这里会有清单。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Section {
                    let routes = row["routes"] as? [String] ?? ["default"]
                    HStack(spacing: 6) {
                        ForEach(routes, id: \.self) { route in
                            Text(route)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(route == "fast" ? Color.green.opacity(0.16) : Color.blue.opacity(0.14))
                                .cornerRadius(6)
                        }
                        Spacer()
                        Text((row["source"] as? String) ?? "?")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        if let version = row["version"] as? String {
                            Text("v\(version)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    if let intent = row["intent"] as? String {
                        Text(intent)
                            .font(.footnote)
                    }

                    let stats = row["stats"] as? [[String: Any]] ?? []
                    if stats.isEmpty {
                        Text("还没跑过，没有实测数据。")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(Array(stats.enumerated()), id: \.offset) { _, s in
                            HStack {
                                Text((s["route"] as? String) ?? "-")
                                    .font(.system(.caption2, design: .monospaced))
                                    .frame(width: 56, alignment: .leading)
                                Text("p95 \(fmt(s["p95_ms"]))ms")
                                    .font(.system(.caption2, design: .monospaced))
                                Text("avg \(fmt(s["avg_ms"]))ms")
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text("\(s["runs"] as? Int ?? 0) 次")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }

                    if let fast = row["fast_note"] as? String {
                        Text("fast：\(fast)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                } header: {
                    Text((row["name"] as? String) ?? "（无名）")
                }
            }

            Section {
                Text("数据来源：Runner 的 GET /scripts（仅本机回环）。调用方式：script.run{\"name\":\"…\",\"route\":\"fast\"}；路线必须在脚本头注释 @routes 里声明过。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("脚本清单")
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
        .refreshable { await load() }
    }

    private func fmt(_ any: Any?) -> String {
        if let d = any as? Double { return String(format: "%.0f", d) }
        if let i = any as? Int { return String(i) }
        return "—"
    }

    /// 这一页的数据只有 Runner 有：`/scripts` 由 Runner 扫自己的脚本目录得出。
    /// 主 App 的 8201 上同一个路径只会回 `runner_not_ready`（那边没有脚本运行时），
    /// 所以直连 8210，不跟着 `appState.serverAddress` 走。
    private var runnerHost: String { "127.0.0.1:\(runnerPort)" }

    private func load() async {
        guard let url = URL(string: "http://\(runnerHost)/scripts") else { return }
        loading = true
        defer { loading = false }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 5
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                errorText = "返回的内容不是 JSON。"
                return
            }
            if let ok = obj["ok"] as? Bool, ok == false {
                let code = (obj["error"] as? String) ?? "unknown"
                errorText = code == "runner_not_ready"
                    ? "Runner（\(runnerHost)）还没准备好读脚本目录，稍后点右上角刷新。"
                    : "Runner 回了错误：\(code)"
                rows = []
                return
            }
            rows = obj["scripts"] as? [[String: Any]] ?? []
            errorText = nil
        } catch {
            errorText = "连不上 Runner（\(runnerHost)）。先把 Runner 打开——这一页的清单只有 Runner 有，主 App 的 \(appState.serverPort) 不提供这个接口。"
            rows = []
        }
    }
}
