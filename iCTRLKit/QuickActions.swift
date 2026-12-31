import Foundation

/// `/quick` 的动作表 —— 分发与文档的唯一来源。
///
/// 1.0.35 里这张表存在两份：`handleQuick` 的 switch（谁被承认、要不要 token）和
/// `quickHelp()` 里手写的字典。加一个动作要改两处，忘一处就变成「文档说有、实际 400」
/// 或者反过来。现在两者都从 `quickActions` 读：不在这张表里的 action 一律 400。
struct QuickActionSpec {
    /// URL 里 `?action=` 的取值。
    let name: String
    /// 转发到的 RPC 方法。
    let rpc: String
    /// "none" 或 "token"。
    let auth: String
    /// 人读的参数说明（直接进手册，不另写一份）。
    let params: String
    /// 示例查询串（含前导 `?`），拼上 endpoint 就能用。
    let examples: [String]

    var needsToken: Bool { auth == "token" }
}

extension JSONRPCServer {

    static let quickActions: [QuickActionSpec] = [
        QuickActionSpec(
            name: "help", rpc: "(built-in)", auth: "none",
            params: "(none)",
            examples: ["?action=help"]),
        QuickActionSpec(
            name: "dim", rpc: "set_brightness", auth: "none",
            params: "level=0..1（默认 0，最暗）",
            examples: ["?action=dim", "?action=dim&level=0.3"]),
        QuickActionSpec(
            name: "bright", rpc: "set_brightness", auth: "none",
            params: "level=0..1（默认 1，最亮）",
            examples: ["?action=bright"]),
        QuickActionSpec(
            name: "idle", rpc: "set_idle_timer", auth: "none",
            params: "on=1|0（默认 1，=关闭自动锁屏/常亮）",
            examples: ["?action=idle&on=1", "?action=idle&on=0"]),
        QuickActionSpec(
            name: "status", rpc: "status", auth: "none",
            params: "(none)",
            examples: ["?action=status"]),
        QuickActionSpec(
            name: "script", rpc: "script.run", auth: "token",
            params: "name=<已保存脚本名>，可选 args=<JSON>、timeout_ms=、max_calls=，且必须带 token=<quick_token>",
            examples: ["?action=script&name=acceptance&token=<quick_token>"]),
    ]

    static func quickAction(_ name: String) -> QuickActionSpec? {
        quickActions.first { $0.name == name.lowercased() }
    }

    /// 动作 → RPC 参数。鉴权与未知动作由 `handleQuick` 统一处理，这里只管参数形状。
    /// 返回的 `debounceKey` 为空表示这个动作不做 0.7 秒幂等回放。
    static func quickParams(_ spec: QuickActionSpec, query q: [String: String])
        -> (params: [String: JSONValue], debounceKey: String,
            error: (status: Int, code: String, message: String)?) {

        var params: [String: JSONValue] = [:]
        var debounceKey = spec.name

        switch spec.name {
        case "dim", "bright":
            var level: Double = (spec.name == "dim") ? 0 : 1
            if let raw = q["level"] ?? q["value"] ?? q["v"], let d = Double(raw) {
                level = Swift.min(Swift.max(d, 0), 1)
            }
            params["brightness"] = .double(level)
            debounceKey = "brightness|\(level)"

        case "idle":
            let raw = (q["on"] ?? q["disabled"] ?? "1").lowercased()
            let on = ["1", "true", "yes", "on"].contains(raw)
            params["disabled"] = .bool(on)
            debounceKey = "idle|\(on)"

        case "status":
            debounceKey = ""

        case "script":
            let name = (q["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                return (params, "", (400, "name_required",
                                     "script needs name=<saved script>; script.list shows the names."))
            }
            params["name"] = .string(name)
            if let raw = q["args"], !raw.isEmpty, let data = raw.data(using: .utf8),
               let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
                params["args"] = value
            }
            if let raw = q["timeout_ms"], let d = Double(raw) { params["timeout_ms"] = .double(d) }
            if let raw = q["max_calls"], let i = Int(raw) { params["max_calls"] = .int(i) }
            debounceKey = ""

        default:
            debounceKey = ""
        }

        return (params, debounceKey, nil)
    }
}
