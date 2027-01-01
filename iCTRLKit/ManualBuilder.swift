import Foundation

/// 运行时才知道的那部分事实。
///
/// `iCTRLKit` 同时编进 App 和 Runner 两个 target，而 callable 白名单、配置键表只存在于
/// Runner 侧的类型里。所以由 Runner 在启动时把这些填进来，App 侧留空——App 的说明书页面
/// 本来就优先读端点，读不到才用打包的离线版。
enum ManualRuntime {
    /// 脚本可调用方法白名单（运行时真实值，不手抄）。
    static var callable: [String] = []
    static var denied: [String] = []
    /// 配置键的真实表和默认值。
    static var configKeys: [(key: String, kind: String, fallback: String)] = []
    /// 脚本里声明的路线集合（双路线）。
    static var scriptRoutes: [String] = ["fast", "ai"]
}

/// 中文说明书的唯一生成器。
///
/// 三份输入拼出四种输出：
///   RPCMethodRegistry（结构）+ ManualZh（中文摘要/分组/示例）+ Manual.md（叙事与占位符）
///     → Markdown（人）/ JSON（AI 索引）/ HTML（WebView）/ 单节或单方法（省 token）
///
/// 设计原则：**生成逻辑失败也不能 500**。任何一段拼不出来就退回英文描述或整篇打包版，
/// 并在输出里显式说明降级原因——手册最不该做的就是因为手册本身出错而拿不到手册。
enum ManualBuilder {

    // MARK: - 版本

    static var versionPair: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    // MARK: - 端点表（唯一真相）

    struct Endpoint {
        let path: String
        let method: String
        let auth: String
        let purpose: String
    }

    static let endpoints: [Endpoint] = [
        Endpoint(path: "/", method: "GET", auth: "免", purpose: "按 Accept 协商：json=schema / html=文档页 / 默认=SKILL.md"),
        Endpoint(path: "/schema", method: "GET", auth: "免", purpose: "机器可读的方法清单（英文）"),
        Endpoint(path: "/skill", method: "GET", auth: "免", purpose: "英文 AI 手册（SKILL.md 原文）"),
        Endpoint(path: "/docs", method: "GET", auth: "免", purpose: "英文网页版文档"),
        Endpoint(path: "/manual", method: "GET", auth: "免", purpose: "**中文说明书**；?format=md|html|json，?section=，?method="),
        Endpoint(path: "/help", method: "GET", auth: "免", purpose: "302 → /manual"),
        Endpoint(path: "/whoami", method: "GET", auth: "免", purpose: "设备 id、协议版本、版本号、client_name"),
        Endpoint(path: "/quick", method: "GET", auth: "分级", purpose: "快捷指令入口：亮度/常亮/状态免 token，跑脚本要 token（仅 127.0.0.1）"),
        Endpoint(path: "/pair", method: "POST", auth: "设备上确认", purpose: "首次配对，拿加密信封用的密钥"),
        Endpoint(path: "/rpc", method: "POST", auth: "加密信封", purpose: "所有 RPC 方法走这里"),
        Endpoint(path: "/logs", method: "GET", auth: "一次性票", purpose: "日志全文（票由 stream_ticket 换）"),
        Endpoint(path: "/logs/files", method: "GET", auth: "一次性票", purpose: "日志文件清单"),
        Endpoint(path: "/logs/history", method: "GET", auth: "一次性票", purpose: "历史日志（?date=YYYY-MM-DD）"),
    ]

    struct ErrorRow {
        let code: String
        let meaning: String
        let whatToDo: String
    }

    static let errors: [ErrorRow] = [
        ErrorRow(code: "-32602", meaning: "参数不对（缺必填、超出范围、方法名打错）",
                 whatToDo: "看 message 里的 `Known:` / `Did you mean`，改参数重发；不要换方法硬试"),
        ErrorRow(code: "-32000", meaning: "业务错误（元素找不到、脚本抛异常、脚本名不存在）",
                 whatToDo: "按 message 处理；找元素先 page_source/find_element，脚本看 logs"),
        ErrorRow(code: "-32603", meaning: "服务端内部错误",
                 whatToDo: "reset 重建无障碍连接，再试一次；仍失败调 doctor"),
        ErrorRow(code: "401 / auth_required", meaning: "没有加密信封 / 票过期",
                 whatToDo: "确认走 /rpc 且包了 v1 信封；/logs 用新票"),
        ErrorRow(code: "403 / token_*", meaning: "/quick 的 quick_token 未设或不匹配",
                 whatToDo: "config.set{key:\"quick_token\"} 先设一轮，URL 里带同一个值"),
        ErrorRow(code: "429 / busy", meaning: "/quick 上一个动作还没跑完",
                 whatToDo: "等 1 秒重发；幂等动作 0.7 秒内会自动回放上次结果，不必重发"),
        ErrorRow(code: "TIMEOUT", meaning: "看门狗先回了，动作还在跑",
                 whatToDo: "绝不要blind重试：调 logs{text:\"<方法>\"} 找 `⏱ ✓ <方法>` 再决定"),
    ]

    // MARK: - 对外入口

    /// 返回 (contentType, 正文)。永不抛错：最差也会给出打包版原文并说明降级原因。
    static func render(format: String, section: String?, method: String?) -> (contentType: String, text: String) {
        let fmt = (format == "md" || format == "markdown") ? "md" : format
        if let method = method, !method.isEmpty {
            let body = renderMethod(method)
            return fmt == "json" ? ("application/json; charset=utf-8", jsonString(renderJSON(method: method)))
                : ("text/markdown; charset=utf-8", body)
        }
        switch fmt {
        case "json":
            return ("application/json; charset=utf-8", jsonString(renderJSON(method: nil)))
        case "html":
            return ("text/html; charset=utf-8", htmlPage(markdown(section: section)))
        default:
            return ("text/markdown; charset=utf-8", markdown(section: section))
        }
    }

    // MARK: - Markdown

    static func markdown(section: String?) -> String {
        let narrative = bundledMarkdown()
        var body: String
        if let want = section, !want.isEmpty {
            body = extractSection(narrative, slug: want)
                ?? "# 没有这一节\n\n已知小节：" + sectionSlugs(narrative.sections).joined(separator: ", ") + "\n"
        } else {
            body = narrative.text
        }
        return fill(body, narrative: narrative)
    }

    private struct Narrative {
        let text: String
        let sections: [(slug: String, title: String, body: String)]
    }

    private static func bundledMarkdown() -> Narrative {
        let raw: String
        if let data = JSONRPCServer.bundledResourceData(named: "Manual", ext: "md"),
           let s = String(data: data, encoding: .utf8) {
            raw = s
        } else {
            raw = "# 掌舵中文说明书\n\n打包的中文手册资源缺失（Manual.md 没进 bundle）。"
                + "机器可读的方法清单见 `GET /schema`，英文手册见 `GET /skill`。\n"
        }
        return Narrative(text: raw, sections: splitSections(raw))
    }

    /// Manual.md 的分节约定：`## <slug> | <标题>`。人写作简单，解析无歧义。
    private static func splitSections(_ text: String) -> [(slug: String, title: String, body: String)] {
        var out: [(String, String, String)] = []
        var currentSlug: String?
        var currentTitle = ""
        var buffer: [String] = []
        func flush() {
            if let slug = currentSlug, !slug.isEmpty {
                out.append((slug, currentTitle, buffer.joined(separator: "\n")))
            }
            buffer = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("## "), line.contains("|") {
                flush()
                let rest = String(line.dropFirst(3))
                let parts = rest.components(separatedBy: "|")
                currentSlug = parts[0].trimmingCharacters(in: .whitespaces)
                currentTitle = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : currentSlug ?? ""
            } else {
                buffer.append(line)
            }
        }
        flush()
        return out
    }

    private static func sectionSlugs(_ sections: [(slug: String, title: String, body: String)]) -> [String] {
        sections.map { $0.slug }
    }

    private static func extractSection(_ narrative: Narrative, slug: String) -> String? {
        let want = slug.lowercased()
        guard let hit = narrative.sections.first(where: { $0.slug.lowercased() == want }) else { return nil }
        return "## \(hit.title)\n" + fill(hit.body, narrative: narrative)
    }

    /// 占位符替换。全部是纯函数，失败就留空并在文末注明，绝不抛。
    private static func fill(_ body: String, narrative: Narrative) -> String {
        var text = body
        let methods = RPCMethodRegistry.methods
        text = text.replacingOccurrences(of: "{{VERSION}}", with: versionPair)
        text = text.replacingOccurrences(of: "{{ENDPOINTS}}", with: endpointsTable())
        text = text.replacingOccurrences(of: "{{QUICK}}", with: quickTable())
        text = text.replacingOccurrences(of: "{{METHODS_INDEX}}", with: methodsIndex(methods))
        text = text.replacingOccurrences(of: "{{METHODS}}", with: methodsDetail(methods))
        text = text.replacingOccurrences(of: "{{SCRIPTS_CALLABLE}}", with: callableTable())
        text = text.replacingOccurrences(of: "{{SCRIPTS_STATS}}", with: statsTable())
        text = text.replacingOccurrences(of: "{{CONFIG}}", with: configTable())
        text = text.replacingOccurrences(of: "{{ERRORS}}", with: errorsTable())
        text = text.replacingOccurrences(of: "{{CHANGELOG}}", with: changelog())
        text = text.replacingOccurrences(of: "{{SECTIONS}}", with:
            narrative.sections.map { "- `\($0.slug)` — \($0.title)" }.joined(separator: "\n"))
        return text
    }

    // MARK: - 表格片段

    private static func endpointsTable() -> String {
        var rows = ["| 端点 | 方法 | 鉴权 | 用途 |", "| --- | --- | --- | --- |"]
        for e in endpoints {
            rows.append("| `\(e.path)` | \(e.method) | \(e.auth) | \(e.purpose) |")
        }
        return rows.joined(separator: "\n")
    }

    private static func quickTable() -> String {
        var rows = ["| action | 对应 RPC | 鉴权 | 参数 | 示例 |", "| --- | --- | --- | --- | --- |"]
        for spec in JSONRPCServer.quickActions {
            rows.append("| `\(spec.name)` | `\(spec.rpc)` | \(spec.auth == "token" ? "**要 token**" : "免") | \(spec.params) | `\(spec.examples.first ?? "")` |")
        }
        return rows.joined(separator: "\n")
    }

    private static func methodsIndex(_ methods: [RPCMethodDef]) -> String {
        var out: [String] = []
        for group in ManualZh.groupOrder {
            let inGroup = methods.filter { ManualZh.group($0.name) == group }
            if inGroup.isEmpty { continue }
            out.append("**\(group)**")
            for m in inGroup {
                let meta = ManualZh.entry(m.name)
                let zh = meta?.zh ?? "（无中文摘要）" + ManualZh.fallbackSummary(m.description)
                out.append("- `\(m.name)` — \(zh)")
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }

    private static func methodsDetail(_ methods: [RPCMethodDef]) -> String {
        var out: [String] = []
        for group in ManualZh.groupOrder {
            let inGroup = methods.filter { ManualZh.group($0.name) == group }
            if inGroup.isEmpty { continue }
            out.append("### \(group)\n")
            for m in inGroup {
                out.append(methodBlock(m))
            }
        }
        return out.joined(separator: "\n")
    }

    private static func methodBlock(_ m: RPCMethodDef) -> String {
        let meta = ManualZh.entry(m.name)
        let zh = meta?.zh ?? "（无中文摘要）" + ManualZh.fallbackSummary(m.description)
        let required = m.params.filter { $0.required }.map { $0.name }
        let example = meta?.example ?? ManualZh.skeletonExample(name: m.name, requiredParams: required)
        var out: [String] = []
        out.append("#### `\(m.name)`\n")
        out.append("**中文**：\(zh)\n")
        let rule = ManualRules.rule(for: m.name)
        out.append("**避免**：\(rule.avoidWhen)\n")
        out.append("**优先**：\(rule.prefer)\n")
        out.append("**English**：\(m.description)\n")
        if m.params.isEmpty {
            out.append("**参数**：无\n")
        } else {
            out.append("**参数**：")
            for p in m.params {
                let flag = p.required ? "必填" : "可选"
                out.append("- `\(p.name)`（\(p.type)，\(flag)）：\(p.description)")
            }
            out.append("")
        }
        out.append("**返回**：\(m.returns)\n")
        out.append("**示例**：")
        out.append("```json")
        out.append(example)
        out.append("```")
        return out.joined(separator: "\n")
    }

    private static func callableTable() -> String {
        if ManualRuntime.callable.isEmpty {
            return "（Runner 未上报白名单；调 `script.list` 可看运行时的真实 `callable` 数组）"
        }
        var lines = ["脚本能调的方法（\(ManualRuntime.callable.count) 个），一次性全部列出：", ""]
        lines.append(ManualRuntime.callable.map { "`\($0)`" }.joined(separator: "、"))
        lines.append("")
        lines.append("被禁止、脚本里调不到的（\(ManualRuntime.denied.count) 个）：")
        lines.append("")
        lines.append(ManualRuntime.denied.map { "`\($0)`" }.joined(separator: "、"))
        return lines.joined(separator: "\n")
    }

    private static func statsTable() -> String {
        var rows = ["| 字段 | 含义 |", "| --- | --- |",
                    "| `name` / `route` | 脚本名与路线（fast / ai），按这一对分开统计 |",
                    "| `runs` | 跑了几次 |",
                    "| `ok` / `fail` | 成功 / 失败次数 |",
                    "| `avg_ms` | 平均耗时 |",
                    "| `p95_ms` | 95 分位耗时（最近 50 次采样），比平均值更能说明「这条路稳不稳」 |",
                    "| `last_ms` | 最近一次耗时 |",
                    "| `route_declared` | 脚本头注释声明的路线；`script.run` 只接受声明过的 route |"]
        return rows.joined(separator: "\n")
    }

    private static func configTable() -> String {
        if ManualRuntime.configKeys.isEmpty {
            return "（Runner 未上报配置键表；调 `config.get` 可看当前值与 `explicitly_set`）"
        }
        var rows = ["| 键 | 类型 | 默认 |", "| --- | --- | --- |"]
        for c in ManualRuntime.configKeys {
            rows.append("| `\(c.key)` | \(c.kind) | \(c.fallback) |")
        }
        return rows.joined(separator: "\n")
    }

    private static func errorsTable() -> String {
        var rows = ["| 错误 | 含义 | 怎么办 |", "| --- | --- | --- |"]
        for e in errors {
            rows.append("| `\(e.code)` | \(e.meaning) | \(e.whatToDo) |")
        }
        return rows.joined(separator: "\n")
    }

    private static func changelog() -> String {
        if let data = JSONRPCServer.bundledResourceData(named: "CHANGELOG", ext: "md"),
           let s = String(data: data, encoding: .utf8) {
            return s
        }
        return "（CHANGELOG.md 未打进本包）"
    }

    // MARK: - 单方法

    private static func renderMethod(_ name: String) -> String {
        guard let m = RPCMethodRegistry.methods.first(where: { $0.name.lowercased() == name.lowercased() }) else {
            let near = RPCMethodRegistry.methods.map { $0.name }
                .filter { $0.contains(name.lowercased()) || name.lowercased().contains($0) }
            return "# 没有这个方法：\(name)\n\n相近的有："
                + (near.isEmpty ? "（无）" : near.map { "`\($0)`" }.joined(separator: "、"))
                + "\n\n全部方法见 `GET /manual?section=methods`。\n"
        }
        return "# `\(m.name)`\n\n" + methodBlock(m) + "\n"
    }

    // MARK: - RPC `help`

    /// RPC `help`：同一个生成器的加密通道入口。
    /// 不传 format 时按「问的是单点还是全篇」自己选 md / json。
    static func helpResult(params: [String: JSONValue]?) -> ([String: JSONValue]?, JSONRPCError?) {
        let p = params ?? [:]
        let section = text(p["section"])
        let method = text(p["method"] ?? p["m"])
        let explicit = text(p["format"])
        let format = explicit ?? ((section == nil && method == nil) ? "json" : "md")
        let out = render(format: format, section: section, method: method)
        return (["format": .string(format),
                 "content_type": .string(out.contentType),
                 "text": .string(out.text)], nil)
    }

    private static func text(_ v: JSONValue?) -> String? {
        guard let v = v else { return nil }
        if case .string(let s) = v {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        return nil
    }

    // MARK: - JSON 索引（AI 首选）

    static func renderJSON(method: String?) -> [String: Any] {
        let methods = RPCMethodRegistry.methods
        var groups: [[String: Any]] = []
        for group in ManualZh.groupOrder {
            let inGroup = methods.filter { ManualZh.group($0.name) == group }
            if inGroup.isEmpty { continue }
            var rows: [[String: Any]] = []
            for m in inGroup {
                let meta = ManualZh.entry(m.name)
                let required = m.params.filter { $0.required }.map { $0.name }
                let rule = ManualRules.rule(for: m.name)
                rows.append([
                    "name": m.name,
                    "avoid_when": rule.avoidWhen,
                    "prefer": rule.prefer,
                    "zh": meta?.zh ?? ManualZh.fallbackSummary(m.description),
                    "has_zh": meta != nil,
                    "description": m.description,
                    "params": m.params.map { p -> [String: Any] in
                        ["name": p.name, "type": p.type, "required": p.required, "description": p.description]
                    },
                    "returns": m.returns,
                    "example": meta?.example ?? ManualZh.skeletonExample(name: m.name, requiredParams: required),
                ])
            }
            groups.append(["group": group, "count": rows.count, "methods": rows])
        }

        var doc: [String: Any] = [
            // 红线放最前：JSON 按 key 字母序列化，ai_rules 天然排第一，读索引必然先碰到它。
            "ai_rules": ManualRules.rules.map { ["id": $0.id, "text": $0.text] },
            "rules_version": ManualRules.version,
            "rules_digest": ManualRules.digest,
            "name": "掌舵 zhangduo",
            "version": versionPair,
            "language": "zh",
            "endpoints": endpoints.map { ["path": $0.path, "method": $0.method, "auth": $0.auth, "purpose": $0.purpose] },
            "quick_actions": JSONRPCServer.quickActions.map {
                ["name": $0.name, "rpc": $0.rpc, "auth": $0.auth, "params": $0.params, "example": $0.examples.first ?? ""]
            },
            "groups": groups,
            "method_count": methods.count,
            "scripts": [
                "callable": ManualRuntime.callable,
                "denied": ManualRuntime.denied,
                "routes": ManualRuntime.scriptRoutes,
                "stats_fields": ["name", "route", "runs", "ok", "fail", "avg_ms", "p95_ms", "last_ms"],
            ],
            "config": ManualRuntime.configKeys.map { ["key": $0.key, "kind": $0.kind, "default": $0.fallback] },
            "errors": errors.map { ["code": $0.code, "meaning": $0.meaning, "what_to_do": $0.whatToDo] },
            "sections": bundledMarkdown().sections.map { ["slug": $0.slug, "title": $0.title] },
            "how_to_read": [
                "整篇中文：GET /manual",
                "索引（本 JSON）：GET /manual?format=json",
                "单节：GET /manual?section=<slug>",
                "单方法：GET /manual?method=<name>",
                "走加密通道也能问：help{section|method|format}",
            ],
        ]
        if let method = method, let hit = RPCMethodRegistry.methods.first(where: { $0.name.lowercased() == method.lowercased() }) {
            let meta = ManualZh.entry(hit.name)
            let required = hit.params.filter { $0.required }.map { $0.name }
            let rule = ManualRules.rule(for: hit.name)
            doc = [
                "name": hit.name,
                "avoid_when": rule.avoidWhen,
                "prefer": rule.prefer,
                "zh": meta?.zh ?? ManualZh.fallbackSummary(hit.description),
                "description": hit.description,
                "params": hit.params.map { ["name": $0.name, "type": $0.type, "required": $0.required, "description": $0.description] },
                "returns": hit.returns,
                "example": meta?.example ?? ManualZh.skeletonExample(name: hit.name, requiredParams: required),
            ]
        }
        return doc
    }

    private static func jsonString(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let s = String(data: data, encoding: .utf8) else {
            return "{\"error\":\"手册生成失败\"}"
        }
        return s
    }

    // MARK: - HTML（App 内 WebView 用）

    private static func htmlPage(_ markdownText: String) -> String {
        """
        <!doctype html><html lang="zh"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>掌舵说明 \(versionPair)</title>
        <style>
        :root { color-scheme: light dark; }
        body { font: -apple-system-body; font-family: -apple-system, "PingFang SC", sans-serif;
               margin: 0; padding: 18px 16px 64px; line-height: 1.6; }
        h1 { font-size: 22px; margin: 8px 0 14px; }
        h2 { font-size: 18px; margin: 26px 0 10px; padding-top: 12px; border-top: 1px solid rgba(127,127,127,.25); }
        h3 { font-size: 16px; margin: 20px 0 8px; }
        h4 { font-size: 15px; margin: 16px 0 6px; }
        code { font-family: ui-monospace, Menlo, monospace; font-size: 12.5px;
               background: rgba(127,127,127,.16); padding: 1px 4px; border-radius: 4px; }
        pre { background: rgba(127,127,127,.12); padding: 10px 12px; border-radius: 8px; overflow-x: auto; }
        pre code { background: none; padding: 0; }
        table { border-collapse: collapse; width: 100%; margin: 10px 0; font-size: 13px; display: block; overflow-x: auto; }
        th, td { border: 1px solid rgba(127,127,127,.3); padding: 6px 8px; text-align: left; vertical-align: top; }
        th { background: rgba(127,127,127,.12); }
        ul { padding-left: 22px; } li { margin: 3px 0; }
        .meta { font-size: 12px; opacity: .6; margin-bottom: 12px; }
        </style></head><body>
        <div class="meta">掌舵 · 中文说明书 · 版本 \(versionPair) · 由 GET /manual 实时生成</div>
        \(htmlFromMarkdown(markdownText))
        </body></html>
        """
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func inline(_ s: String) -> String {
        var t = esc(s)
        // 先处理 `code`，避免里面的 ** 被当成粗体
        var parts: [String] = []
        var inCode = false
        for chunk in t.components(separatedBy: "`") {
            parts.append(inCode ? "<code>\(chunk)</code>" : chunk)
            inCode.toggle()
        }
        t = parts.joined()
        while let r = t.range(of: "**"), let r2 = t.range(of: "**", range: r.upperBound..<t.endIndex) {
            let inner = String(t[r.upperBound..<r2.lowerBound])
            t = t.replacingCharacters(in: r.lowerBound..<r2.upperBound, with: "<strong>\(inner)</strong>")
        }
        return t
    }

    /// 极简 Markdown → HTML：标题、围栏代码、表格、列表、段落。
    /// 不用第三方库，也不用 WKWebView 之外的渲染能力——够读就行。
    static func htmlFromMarkdown(_ md: String) -> String {
        let lines = md.components(separatedBy: "\n")
        var out: [String] = []
        var i = 0
        var inCode = false
        var codeBuf: [String] = []
        var listBuf: [String] = []
        var tableBuf: [String] = []

        func flushList() {
            if !listBuf.isEmpty {
                out.append("<ul>" + listBuf.joined() + "</ul>")
                listBuf = []
            }
        }
        func flushTable() {
            guard !tableBuf.isEmpty else { return }
            var html = "<table>"
            for (idx, row) in tableBuf.enumerated() {
                let cells = row.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|")
                if idx == 1, row.contains("---") { continue }
                let tag = idx == 0 ? "th" : "td"
                html += "<tr>" + cells.map { "<\(tag)>\(inline($0.trimmingCharacters(in: .whitespaces)))</\(tag)>" }.joined() + "</tr>"
            }
            html += "</table>"
            out.append(html)
            tableBuf = []
        }

        while i < lines.count {
            let line = lines[i]
            if line.hasPrefix("```") {
                if inCode {
                    out.append("<pre><code>" + esc(codeBuf.joined(separator: "\n")) + "</code></pre>")
                    codeBuf = []
                    inCode = false
                } else {
                    flushList(); flushTable()
                    inCode = true
                }
                i += 1
                continue
            }
            if inCode {
                codeBuf.append(line)
                i += 1
                continue
            }
            if line.hasPrefix("|") {
                flushList()
                tableBuf.append(line)
                i += 1
                continue
            } else {
                flushTable()
            }
            if line.hasPrefix("### ") {
                flushList(); out.append("<h3>\(inline(String(line.dropFirst(4))))</h3>")
            } else if line.hasPrefix("## ") {
                flushList(); out.append("<h2>\(inline(String(line.dropFirst(3))))</h2>")
            } else if line.hasPrefix("# ") {
                flushList(); out.append("<h1>\(inline(String(line.dropFirst(2))))</h1>")
            } else if line.hasPrefix("- ") {
                listBuf.append("<li>\(inline(String(line.dropFirst(2))))</li>")
            } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flushList()
            } else {
                flushList(); out.append("<p>\(inline(line))</p>")
            }
            i += 1
        }
        if inCode, !codeBuf.isEmpty {
            out.append("<pre><code>" + esc(codeBuf.joined(separator: "\n")) + "</code></pre>")
        }
        flushList(); flushTable()
        return out.joined(separator: "\n")
    }
}
