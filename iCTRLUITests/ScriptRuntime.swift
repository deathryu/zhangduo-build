import Foundation
import JavaScriptCore
import CryptoKit

// MARK: - 脚本层（L2）
//
// 为什么是脚本而不是"下发二进制"：iOS 不允许 dlopen 一个不在签名里的
// Mach-O —— AMFI 要求二进制的签名与随包的 embedded.mobileprovision 匹配，
// 而免费证书的 profile 只有 7 天，重签一次就等于重装一次。所以"App 内升级
// 功能"只有一条路：把可变的逻辑做成数据。脚本就是数据。
//
// JavaScriptCore 是系统自带框架，不需要额外 entitlement，也不用再签一次名；
// 脚本改了立刻生效，不用重装整包。
//
// 边界写在白名单上：脚本只能**组合**现有 RPC 方法，加不了新能力。新增读屏
// 逻辑、新的私有 API、性能优化仍然要发版。这是平台边界，不是实现偷懒。

enum ZhangduoScriptStore {

    /// 脚本里不许调的：会改服务端设置的、会把自己关掉的、以及脚本自身
    /// （否则一个 script.run 就能无限递归下去）。
    static let denied: Set<String> = [
        "script.run", "script_run", "script.list", "script_list",
        "script.save", "script_save", "script.delete", "script_delete",
        "script.reload", "script_reload", "script.schema", "script_schema",
        "config", "config.set", "config_set",
    ]

    /// 脚本能调的方法，bootstrap 据此生成 zd.* —— 白名单外的摸不到。
    static let callable: [String] = [
        "tap", "double_tap", "long_press", "swipe", "page", "page_down", "page_up",
        "page_source", "screenshot", "stream", "find_element",
        "find_and_tap", "type", "type_text", "clear_text",
        "drag", "wait", "home", "lock", "unlock", "is_locked", "launch_app",
        "activate_app", "terminate_app", "app_recent", "list_apps", "resolve_app",
        "device_info", "status", "logs", "cleanup", "doctor",
        "page_signature", "page_diff", "chat_anchors", "chat_messages",
        "chat_transcript", "wait_change", "config_get", "config.get",
        "pasteboard_get", "set_brightness", "get_brightness",
        "set_idle_timer", "gesture", "app_cache", "icon_memory",
    ]

    /// 打进包里的保底脚本。换脚本这件事永远有兜底，不会把设备弄成砖。
    static let builtin: [String: String] = [
        "chat_digest": """
        // @version 1.0.0
        // chat_digest: 取最近 N 条聊天记录，一行一条
        // 一次 chat_messages 取完，不做"读屏 + 翻页 + 再读屏"的循环。
        function run(zd, args) {
          var last = (args && args.last) || 5;
          var r = zd.chat_messages({ last: last });
          var msgs = (r && r.messages) || [];
          var lines = [];
          for (var i = 0; i < msgs.length; i++) {
            var m = msgs[i] || {};
            lines.push((m.side || '?') + ' | ' + (m.text || ''));
          }
          return { count: msgs.length, scanned: r && r.scanned, lines: lines };
        }
        """,

        "anchor_report": """
        // @version 1.0.0
        // anchor_report: 读聊天页锚点，直接给出可读结论
        function run(zd, args) {
          var a = zd.chat_anchors({});
          var state = (a && a.running) ? 'running' : ((a && a.mic) ? 'idle' : 'unknown');
          return { state: state, anchors: a };
        }
        """,
        "acceptance": """
        // @version 1.0.0
        // acceptance: 一条命令跑完发版验收，输出 pass/fail 和每一项耗时。
        // 只读：不点击、不滚动、不改配置，跑完设备停在原页面。
        // 用法: script.run{name:"acceptance"}；要看聊天页加 args:{chat:true}。
        function run(zd, args) {
          var a = args || {};
          var t0 = Date.now();
          var checks = [];
          var surface = 0;
          var st = null;

          function push(name, ok, ms, detail) {
            checks.push({ name: name, ok: !!ok, ms: ms, detail: detail || {} });
          }

          function probe(name, fn) {
            var s = Date.now();
            var r;
            try {
              r = fn();
            } catch (e) {
              push(name, false, Date.now() - s, { error: String((e && e.message) || e) });
              return null;
            }
            var ms = Date.now() - s;
            push(name, !!(r && r.ok), ms, (r && r.detail) || {});
            return r;
          }

          // 1. 服务活着、版本对得上
          st = probe("status", function () {
            var x = zd.status({});
            return { ok: !!x && !!x.version, detail: {
              version: x && x.version,
              foreground: x && x.foreground_bundle,
              uptime_s: x && x.uptime_s,
              background_remaining_s: x && x.background_remaining_s
            } };
          });

          // 2. 坐标空间：点击用点、截图用像素，两者必须按 scale 对齐
          probe("device_info", function () {
            var d = zd.device_info({});
            var pointsOk = !!(d && d.point_width > 0 && d.point_height > 0);
            var pixelOk = !!(d && d.pixel_width > 0 && d.pixel_height > 0);
            var scaleOk = !!(d && d.scale > 0 && Math.abs(d.pixel_width / d.point_width - d.scale) < 0.2);
            return { ok: !!(pointsOk && pixelOk && scaleOk), detail: {
              point: d ? d.point_width + "x" + d.point_height : "?",
              pixel: d ? d.pixel_width + "x" + d.pixel_height : "?",
              scale: d && d.scale,
              runner: d && d.server_version
            } };
          });

          // 3. 树读：慢读通道要能出签名，这是找元素的地基
          probe("page_signature", function () {
            var x = zd.page_signature({ fresh: true, max_elements: 30 });
            return { ok: !!(x && x.signature && x.nodes > 0), detail: {
              signature: x && x.signature,
              nodes: x && x.nodes,
              chars: x && x.chars,
              snapshot_ms: x && x.snapshot_ms,
              walk_ms: x && x.walk_ms
            } };
          });

          // 4. 动作通道：一次 wait 能落地，说明动作队列没被长读堵死
          probe("action_lane", function () {
            var w = zd.wait({ duration: 0.2 });
            return { ok: !!w, detail: { message: w && w.message } };
          });

          // 5. 应用枚举（app_cache 的真实调用方）
          probe("app_recent", function () {
            var x = zd.app_recent({ limit: 3 });
            return { ok: !!(x && typeof x.count === "number"), detail: {
              count: x && x.count,
              foreground: x && x.foreground_bundle
            } };
          });

          // 6. 健康检查：AX 查询、缓存条数、探针耗时
          probe("doctor", function () {
            var d = zd.doctor({});
            return { ok: !!(d && d.version && d.query_ok !== false), detail: {
              query_ok: d && d.query_ok,
              probe_ms: d && d.probe_ms,
              app_cache_entries: d && d.app_cache_entries,
              foreground: d && d.foreground_bundle
            } };
          });

          // 7. 零 token 探针：只读数量与签名，帧数据用完就丢，不进返回值
          if (a.stream !== false) {
            probe("stream_probe", function () {
              var x = zd.stream({ fps: 0.2, count: 1, quality: 0.1, scale: 0.1, changed_only: true });
              var f = (x && x.frames && x.frames[0]) || {};
              return { ok: !!(x && x.count >= 1 && f.signature), detail: {
                count: x && x.count,
                skipped_unchanged: x && x.skipped_unchanged,
                bytes: f.bytes,
                signature: f.signature,
                at_ms: f.at_ms
              } };
            });
          }

          // 8. 聊天页三件套（默认不跑：要聊天界面在前台才有意义）
          if (a.chat === true) {
            probe("chat_anchors", function () {
              var c = zd.chat_anchors({});
              var an = (c && c.anchors && c.anchors[0]) || {};
              return { ok: !!(c && c.bundle), detail: {
                bundle: c && c.bundle,
                mic: an.mic,
                send: an.send,
                running: an.running
              } };
            });
            probe("chat_messages", function () {
              var m = zd.chat_messages({ last: 3 });
              return { ok: !!(m && m.messages), detail: {
                count: (m && m.messages) ? m.messages.length : 0,
                scanned: m && m.scanned
              } };
            });
          }

          // 9. 无字按钮记忆库：list 结构对，page_signature 确实带出 icons/unlabeled
          //    只读：不写标注、不点、不滚。
          probe("icon_memory", function () {
            var l = zd.icon_memory({ action: "list", limit: 1 });
            var p = zd.page_signature({ max_elements: 5 });
            var isArr = function (v) { return !!v && typeof v.length === "number"; };
            var ok = !!(l && l.op === "list" && typeof l.count === "number"
                        && p && isArr(p.icons) && isArr(p.unlabeled));
            var withFp = 0;
            if (p && isArr(p.icons)) {
              for (var i = 0; i < p.icons.length; i++) {
                if (p.icons[i] && p.icons[i].fp) { withFp += 1; }
              }
            }
            return { ok: ok, detail: {
              notes: l && l.count,
              icons: (p && isArr(p.icons)) ? p.icons.length : -1,
              with_fp: withFp,
              unlabeled: (p && isArr(p.unlabeled)) ? p.unlabeled.length : -1,
              bundle: l && l.bundle
            } };
          });

          // 10. 白名单没被改空：zd 上摸得到的方法数
          probe("script_surface", function () {
            var n = 0;
            for (var k in zd) {
              if (k !== "log") { n += 1; }
            }
            surface = n;
            return { ok: n >= 45, detail: { callable: n } };
          });

          var passed = 0;
          var failed = 0;
          var bad = [];
          for (var i = 0; i < checks.length; i++) {
            if (checks[i].ok) { passed += 1; } else { failed += 1; bad.push(checks[i].name); }
          }
          return {
            verdict: failed === 0 ? "pass" : "fail",
            passed: passed,
            failed: failed,
            failed_checks: bad,
            total_ms: Date.now() - t0,
            runner: (st && st.detail && st.detail.version) || "?",
            foreground: (st && st.detail && st.detail.foreground) || "?",
            callable: surface,
            checks: checks,
            not_covered: [
              "tap / swipe / scroll_until_stable 有意不跑：会移动设备当前页面",
              "script 队列 wedged 与 max_calls 熔断无法自测：script.run 对脚本本身不可见",
              "加密信封与配对不在脚本层，由客户端侧验证"
            ]
          };
        }
        """,
        "dual_route_demo": """
        // @version 1.0.0
        // @intent 双路线示范：同一次任务，快路只发一次调用，慢路先读页面再决定
        // @routes fast, ai
        // @fast 只发一次无副作用调用，约 100ms；页面结构改版也影响不到它
        function run(zd, args) {
          var route = (args && args.route) || 'fast';
          if (route === 'fast') {
            var b = zd.get_brightness({});
            return { route: 'fast', brightness: b };
          }
          var tree = zd.page_source({ visible_only: true, max_elements: 60 });
          var elements = (tree && tree.elements) || [];
          if (!elements.length) {
            zd.request({ why: 'empty tree on the ai route', want: ['elements'] });
          }
          return { route: 'ai', elements: elements.length };
        }
        """,
    ]

    static var runs = 0

    static var directory: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        return base.appendingPathComponent("Scripts", isDirectory: true)
    }

    static func sanitize(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.range(of: "^[A-Za-z0-9._-]{1,64}$", options: .regularExpression) != nil else {
            return nil
        }
        return t
    }

    static func path(_ name: String) -> URL {
        directory.appendingPathComponent("\(name).js")
    }

    /// 只认脚本头部的 // @version x.y.z，不做复杂解析。
    // MARK: - 参数契约（action 模型的落点）

    /// 契约侧车：<name>.schema.json。脚本正文保持纯 JS，契约单独一份文件——
    /// 改契约不用重写脚本，也不会和代码搅在一起。按 name 拼路径而不是从
    /// .js 路径去扩展名：name 允许带点，去掉"扩展名"会把 a.b 变成 a。
    static func schemaPath(_ name: String) -> URL {
        directory.appendingPathComponent(name + ".schema.json")
    }

    /// 读侧车。返回 (input 原文, output 原文)，没有就是 (nil, nil)。
    static func storedSchema(_ name: String) -> (input: String?, output: String?) {
        guard let data = try? Data(contentsOf: schemaPath(name)),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return (nil, nil) }
        return (obj["input"] as? String, obj["output"] as? String)
    }

    /// 写侧车；两个都给 nil 就把文件删掉，不留空壳。
    @discardableResult
    static func storeSchema(_ name: String, input: String?, output: String?) -> Bool {
        guard input != nil || output != nil else {
            try? FileManager.default.removeItem(at: schemaPath(name))
            return true
        }
        var obj: [String: Any] = [:]
        if let i = input { obj["input"] = i }
        if let o = output { obj["output"] = o }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
            return false
        }
        return (try? data.write(to: schemaPath(name), options: .atomic)) != nil
    }

    /// 一个脚本的契约：侧车优先，其次头注释。侧车能盖住内置脚本的声明，
    /// 所以内置脚本也能被改契约而不必改包。
    static func schemaBundle(name: String, code: String) -> (input: String?, output: String?) {
        let m = meta(code)
        let stored = storedSchema(name)
        return (stored.input ?? m.inputSchema, stored.output ?? m.outputSchema)
    }

    static func version(_ code: String) -> String? {
        for line in code.split(separator: "\n").prefix(8) {
            let s = String(line)
            guard let r = s.range(of: "@version") else { continue }
            let tail = s[r.upperBound...].trimmingCharacters(in: .whitespaces)
            let v = tail.split(separator: " ").first.map(String.init) ?? tail
            if !v.isEmpty { return v }
        }
        return nil
    }

    // MARK: - 头注释（路线 / 意图）

    /// 脚本头部声明的元信息。只认 `// @key value` 这一种写法——不猜、不推断：
    /// 没写 `@routes` 就是「只有默认一条路」，不会假装它能跑两条。
    struct Meta {
        var version: String?
        var intent: String?
        var routes: [String] = []
        var fast: String?
        var requires: [String] = []
        /// 头注释 // @input {...} 声明的参数契约。存原始 JSON 文本，不解析成对象——
        /// 返回给调用方时一字不改，免得二次序列化把顺序和数字格式搞走样。
        var inputSchema: String?
        /// 头注释 // @output {...}。
        var outputSchema: String?
    }

    static func meta(_ code: String) -> Meta {
        var m = Meta()
        for line in code.split(separator: "\n").prefix(24) {
            let s = String(line).trimmingCharacters(in: .whitespaces)
            guard s.hasPrefix("//"), let at = s.range(of: "@") else { continue }
            let rest = s[at.upperBound...].trimmingCharacters(in: .whitespaces)
            let kv = rest.split(separator: " ", maxSplits: 1)
            guard let key = kv.first.map(String.init)?.lowercased() else { continue }
            let value = kv.count > 1 ? String(kv[1]).trimmingCharacters(in: .whitespaces) : ""
            switch key {
            case "version": m.version = value
            case "intent": m.intent = value
            case "routes":
                m.routes = value.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    .filter { !$0.isEmpty }
            case "fast": m.fast = value
            case "requires":
                m.requires = value.split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            case "input": m.inputSchema = value.isEmpty ? nil : value
            case "output": m.outputSchema = value.isEmpty ? nil : value
            default: break
            }
        }
        return m
    }

    // MARK: - 双路线的真实速度

    /// 一条路线（脚本 × route）的实测记录。只统计，不评价。
    final class RouteStats {
        var runs = 0
        var ok = 0
        var fail = 0
        var totalMs: Double = 0
        var lastMs: Double = 0
        var samples: [Double] = []
    }

    static var stats: [String: RouteStats] = [:]
    static let statsLock = NSLock()

    static func record(name: String, route: String, ms: Double, ok: Bool) {
        statsLock.lock()
        defer { statsLock.unlock() }
        let key = "\(name)|\(route)"
        let s = stats[key] ?? RouteStats()
        s.runs += 1
        if ok { s.ok += 1 } else { s.fail += 1 }
        s.totalMs += ms
        s.lastMs = ms
        s.samples.append(ms)
        if s.samples.count > 50 { s.samples.removeFirst(s.samples.count - 50) }
        stats[key] = s
    }

    /// p95：样本少于 5 个时报「见过的最慢一次」。宁可保守，也别让 1 个样本
    /// 冒充「95% 的请求都比这快」。
    static func percentile(_ samples: [Double], _ p: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sorted = samples.sorted()
        if sorted.count < 5 { return sorted.last ?? 0 }
        let idx = Swift.min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))
        return sorted[idx]
    }

    struct StatsRow {
        let name: String
        let route: String
        let runs: Int
        let ok: Int
        let fail: Int
        let avgMs: Double
        let p95Ms: Double
        let lastMs: Double
    }

    static func statsRows() -> [StatsRow] {
        statsLock.lock()
        let snapshot = stats
        statsLock.unlock()
        var rows: [StatsRow] = []
        for (key, s) in snapshot {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            let name = parts.first ?? key
            let route = parts.count > 1 ? parts[1] : "default"
            rows.append(StatsRow(name: name, route: route, runs: s.runs, ok: s.ok, fail: s.fail,
                                 avgMs: s.runs > 0 ? s.totalMs / Double(s.runs) : 0,
                                 p95Ms: percentile(s.samples, 0.95),
                                 lastMs: s.lastMs))
        }
        return rows.sorted { a, b in
            a.name == b.name ? a.route < b.route : a.name < b.name
        }
    }

    static func sha(_ code: String) -> String {
        SHA256.hash(data: Data(code.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func shortSHA(_ code: String) -> String {
        String(sha(code).prefix(16))
    }

    static func savedNames() -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return []
        }
        return items.filter { $0.hasSuffix(".js") }.map { String($0.dropLast(3)) }.sorted()
    }

    /// Foundation 值 → JSONValue。布尔必须先于数字判断（NSNumber 也接受 true）。
    static func jsonValue(_ any: Any) -> JSONValue {
        if any is NSNull { return .null }
        if let s = any as? String { return .string(s) }
        if let n = any as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            let d = n.doubleValue
            if d == d.rounded(), abs(d) < 9_000_000_000_000_000 { return .int(n.intValue) }
            return .double(d)
        }
        if let a = any as? [Any] { return .array(a.map { jsonValue($0) }) }
        if let o = any as? [String: Any] { return .object(o.mapValues { jsonValue($0) }) }
        if let o = any as? [AnyHashable: Any] {
            var out: [String: JSONValue] = [:]
            for (k, v) in o { out[String(describing: k)] = jsonValue(v) }
            return .object(out)
        }
        return .string(String(describing: any))
    }
}

// MARK: - RPC 方法

extension ActionHandler {

    /// script.list —— 装了哪些脚本、版本、来源。
    func scriptList() -> ([String: JSONValue]?, JSONRPCError?) {
        var rows: [JSONValue] = []
        let fm = FileManager.default
        for name in ZhangduoScriptStore.savedNames() {
            let url = ZhangduoScriptStore.path(name)
            guard let code = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? code.utf8.count
            var row: [String: JSONValue] = [
                "name": .string(name),
                "source": .string("local"),
                "bytes": .int(size),
                "sha256": .string(ZhangduoScriptStore.shortSHA(code)),
            ]
            if let v = ZhangduoScriptStore.version(code) { row["version"] = .string(v) }
            let meta = ZhangduoScriptStore.meta(code)
            if let intent = meta.intent { row["intent"] = .string(intent) }
            row["routes"] = .array((meta.routes.isEmpty ? ["default"] : meta.routes).map { .string($0) })
            if !meta.requires.isEmpty { row["requires"] = .array(meta.requires.map { .string($0) }) }
            if let note = meta.fast { row["fast_note"] = .string(note) }
            let bundle = ZhangduoScriptStore.schemaBundle(name: name, code: code)
            if let parsed = ScriptSchemaCheck.parse(bundle.input) {
                row["input_params"] = .array(ScriptSchemaCheck.propertyNames(parsed).map { .string($0) })
                row["input_required"] = .array(ScriptSchemaCheck.requiredNames(parsed).map { .string($0) })
            }
            if bundle.output != nil { row["has_output_schema"] = .bool(true) }
            rows.append(.object(row))
        }
        for name in ZhangduoScriptStore.builtin.keys.sorted() {
            let code = ZhangduoScriptStore.builtin[name] ?? ""
            var row: [String: JSONValue] = [
                "name": .string(name),
                "source": .string("bundled"),
                "bytes": .int(code.utf8.count),
                "sha256": .string(ZhangduoScriptStore.shortSHA(code)),
            ]
            if let v = ZhangduoScriptStore.version(code) { row["version"] = .string(v) }
            let meta = ZhangduoScriptStore.meta(code)
            if let intent = meta.intent { row["intent"] = .string(intent) }
            row["routes"] = .array((meta.routes.isEmpty ? ["default"] : meta.routes).map { .string($0) })
            if !meta.requires.isEmpty { row["requires"] = .array(meta.requires.map { .string($0) }) }
            if let note = meta.fast { row["fast_note"] = .string(note) }
            let bundle = ZhangduoScriptStore.schemaBundle(name: name, code: code)
            if let parsed = ScriptSchemaCheck.parse(bundle.input) {
                row["input_params"] = .array(ScriptSchemaCheck.propertyNames(parsed).map { .string($0) })
                row["input_required"] = .array(ScriptSchemaCheck.requiredNames(parsed).map { .string($0) })
            }
            if bundle.output != nil { row["has_output_schema"] = .bool(true) }
            rows.append(.object(row))
        }
        let out: [String: JSONValue] = [
            "scripts": .array(rows),
            "count": .int(rows.count),
            "local_count": .int(ZhangduoScriptStore.savedNames().count),
            "bundled_count": .int(ZhangduoScriptStore.builtin.count),
            "storage": .string(ZhangduoScriptStore.directory.path),
            "callable": .array(ZhangduoScriptStore.callable.map { .string($0) }),
            "denied": .array(ZhangduoScriptStore.denied.sorted().map { .string($0) }),
            "routes": .array(["fast", "ai"].map { .string($0) }),
            "stats": .array(ZhangduoScriptStore.statsRows().map { row -> JSONValue in
                .object([
                    "name": .string(row.name),
                    "route": .string(row.route),
                    "runs": .int(row.runs),
                    "ok": .int(row.ok),
                    "fail": .int(row.fail),
                    "avg_ms": .double((row.avgMs * 10).rounded() / 10),
                    "p95_ms": .double((row.p95Ms * 10).rounded() / 10),
                ])
            }),
            "note": .string(
                "A script is data, not code: it can only combine the methods in `callable`, so changing "
                + "a flow needs no reinstall while adding a capability still does. Save with "
                + "script.save{name, code}, run with script.run{name}. A local script wins over a "
                + "bundled one with the same name."),
        ]
        return (out, nil)
    }

    /// script.save —— 写进沙盒。写入前先编译一次，语法不过的直接拒。
    func scriptSave(_ cmd: ActionCommand) -> ([String: JSONValue]?, JSONRPCError?) {
        let p = cmd.rawParams ?? [:]
        let rawName = p["name"]?.stringValue ?? cmd.text ?? ""
        guard let name = ZhangduoScriptStore.sanitize(rawName) else {
            return (nil, JSONRPCError(code: -32602, message:
                "script.save needs name matching [A-Za-z0-9._-]{1,64}.", data: nil))
        }
        guard let code = p["code"]?.stringValue,
              !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (nil, JSONRPCError(code: -32602, message:
                "script.save needs code: the whole script text as a string.", data: nil))
        }
        if code.utf8.count > 128 * 1024 {
            return (nil, JSONRPCError(code: -32602, message:
                "That script is \(code.utf8.count) bytes; the cap is 128KB.", data: nil))
        }
        // 参数契约：可以给 JSON 对象，也可以给 JSON 文本。给了就先校验再落侧车——
        // 一个解析不了的契约等于没有契约，当场拒比运行时静默放行好。
        func schemaText(_ key: String) -> (String?, JSONRPCError?) {
            guard let raw = p[key] else { return (nil, nil) }
            var text: String?
            if let s = raw.stringValue {
                text = s
            } else if let obj = raw.objectValue {
                let plain = obj.mapValues { $0.toAny() }
                if let blob = try? JSONSerialization.data(withJSONObject: plain, options: [.sortedKeys]) {
                    text = String(decoding: blob, as: UTF8.self)
                }
            }
            guard let t = text,
                  !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (nil, JSONRPCError(code: -32602, message:
                    "\(key) must be a JSON object or a JSON string", data: nil))
            }
            guard ScriptSchemaCheck.parse(t) != nil else {
                return (nil, JSONRPCError(code: -32602, message:
                    "\(key) is not a JSON object — a contract that does not parse cannot be enforced", data: nil))
            }
            return (t, nil)
        }
        let (inputSchemaText, inputSchemaErr) = schemaText("input_schema")
        if let e = inputSchemaErr { return (nil, e) }
        let (outputSchemaText, outputSchemaErr) = schemaText("output_schema")
        if let e = outputSchemaErr { return (nil, e) }

        // 语法检查：在干净的 context 里求值。只查语法，不调 run()，所以脚本
        // 顶层的副作用不会在这里发生。
        if let probe = JSContext() {
            var syntaxError: String?
            probe.exceptionHandler = { _, exc in
                if let e = exc { syntaxError = e.toString() }
            }
            _ = probe.evaluateScript(code)
            if let e = syntaxError {
                return (nil, JSONRPCError(code: -32602, message:
                    "The script does not compile: \(e)", data: nil))
            }
            let hasRun = !(probe.objectForKeyedSubscript("run")?.isUndefined ?? true)
            let hasMain = !(probe.objectForKeyedSubscript("main")?.isUndefined ?? true)
            if !hasRun && !hasMain {
                return (nil, JSONRPCError(code: -32602, message:
                    "The script must define function run(zd, args) (or main).", data: nil))
            }
        }
        do {
            try FileManager.default.createDirectory(at: ZhangduoScriptStore.directory,
                                                    withIntermediateDirectories: true)
        } catch {
            return (nil, .serverError("Could not create the script directory: \(error.localizedDescription)"))
        }
        let url = ZhangduoScriptStore.path(name)
        do {
            try code.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return (nil, .serverError("Could not write \(url.path): \(error.localizedDescription)"))
        }
        iCTRLUITests.logBuffer.append("📜 script.save \(name) (\(code.utf8.count) B)")
        var out: [String: JSONValue] = [
            "saved": .bool(true),
            "name": .string(name),
            "bytes": .int(code.utf8.count),
            "sha256": .string(ZhangduoScriptStore.shortSHA(code)),
            "path": .string(url.path),
        ]
        if let v = ZhangduoScriptStore.version(code) { out["version"] = .string(v) }
        if inputSchemaText != nil || outputSchemaText != nil {
            let ok = ZhangduoScriptStore.storeSchema(name, input: inputSchemaText, output: outputSchemaText)
            out["schema_saved"] = .bool(ok)
            if let parsed = ScriptSchemaCheck.parse(inputSchemaText) {
                out["input_params"] = .array(ScriptSchemaCheck.propertyNames(parsed).map { .string($0) })
            }
            if let parsed = ScriptSchemaCheck.parse(outputSchemaText) {
                out["output_required"] = .array(ScriptSchemaCheck.requiredNames(parsed).map { .string($0) })
            }
        }
        out["note"] = .string("Takes effect on the next script.run — no reinstall, no restart.")
        return (out, nil)
    }

    /// script.delete —— 删本地脚本。内置的删不掉，只能被同名本地脚本遮住。
    func scriptDelete(_ cmd: ActionCommand) -> ([String: JSONValue]?, JSONRPCError?) {
        let p = cmd.rawParams ?? [:]
        let rawName = p["name"]?.stringValue ?? cmd.text ?? ""
        guard let name = ZhangduoScriptStore.sanitize(rawName) else {
            return (nil, JSONRPCError(code: -32602, message: "script.delete needs name.", data: nil))
        }
        let url = ZhangduoScriptStore.path(name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            let bundled = ZhangduoScriptStore.builtin[name] != nil
            return (nil, JSONRPCError(code: -32602, message: bundled
                ? "'\(name)' is a bundled script and cannot be deleted — it lives inside the app. Save a local script of the same name to override it."
                : "'\(name)' is not installed. script.list shows what is.", data: nil))
        }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            return (nil, .serverError("Could not delete \(url.path): \(error.localizedDescription)"))
        }
        // 侧车跟着脚本走：脚本没了，契约留着只会变成孤儿文件。
        ZhangduoScriptStore.storeSchema(name, input: nil, output: nil)
        iCTRLUITests.logBuffer.append("🗑️ script.delete \(name)")
        let fellBack = ZhangduoScriptStore.builtin[name] != nil
        return ([
            "deleted": .bool(true),
            "name": .string(name),
            "fell_back_to_bundled": .bool(fellBack),
            "note": .string(fellBack
                ? "The bundled version of this name is active again."
                : "Gone — script.list no longer shows it."),
        ], nil)
    }

    /// script.reload —— 每次 run 都是新建 context，所以这里只清计数。
    func scriptReload() -> ([String: JSONValue]?, JSONRPCError?) {
        ZhangduoScriptStore.runs = 0
        iCTRLUITests.logBuffer.append("🔄 script.reload")
        return ([
            "reloaded": .bool(true),
            "runs_since_reload": .int(0),
            "local_count": .int(ZhangduoScriptStore.savedNames().count),
            "bundled_count": .int(ZhangduoScriptStore.builtin.count),
            "note": .string(
                "Every script.run already builds a fresh JS context, so a saved script is live "
                + "immediately. This call clears the run counter and is otherwise a no-op."),
        ], nil)
    }

    /// script.run —— 内联 code 优先，其次本地脚本，最后内置脚本。
    /// script.stats —— 哪条路线真的快。
    ///
    /// 按 (脚本, 路线) 分开统计，不做跨路线平均：同一脚本的两条路差一倍是常态，
    /// 平均一下正好把「哪条不能当默认」这件事抹掉。
    func scriptStats(_ cmd: ActionCommand) -> ([String: JSONValue]?, JSONRPCError?) {
        let filter = (cmd.rawParams?["name"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [JSONValue] = []
        for r in ZhangduoScriptStore.statsRows() where filter.isEmpty || r.name == filter {
            rows.append(.object([
                "name": .string(r.name),
                "route": .string(r.route),
                "runs": .int(r.runs),
                "ok": .int(r.ok),
                "fail": .int(r.fail),
                "avg_ms": .double((r.avgMs * 10).rounded() / 10),
                "p95_ms": .double((r.p95Ms * 10).rounded() / 10),
                "last_ms": .double((r.lastMs * 10).rounded() / 10),
            ]))
        }
        return ([
            "stats": .array(rows),
            "count": .int(rows.count),
            "fields": .array(["name", "route", "runs", "ok", "fail", "avg_ms", "p95_ms", "last_ms"]
                .map { .string($0) }),
            "note": .string("Keyed by (script, route). p95 is over the last 50 runs; "
                + "with fewer than 5 samples it reports the slowest seen instead."),
        ], nil)
    }

    /// script.schema —— 一个脚本的参数契约与输出声明。
    ///
    /// action 模型的重点不是「能声明 schema」，是「声明了就在执行前被校验」。
    /// 这个方法给调用方两样东西：全部规矩，和一份能直接拿去跑的示例参数。
    func scriptSchema(_ cmd: ActionCommand) -> ([String: JSONValue]?, JSONRPCError?) {
        let p = cmd.rawParams ?? [:]
        let requested = p["name"]?.stringValue ?? cmd.text ?? ""
        guard let name = ZhangduoScriptStore.sanitize(requested) else {
            return (nil, JSONRPCError(code: -32602, message:
                "script.schema needs name. script.list shows the names.", data: nil))
        }
        var code: String
        var source = "local"
        if let saved = try? String(contentsOf: ZhangduoScriptStore.path(name), encoding: .utf8) {
            code = saved
        } else if let built = ZhangduoScriptStore.builtin[name] {
            code = built
            source = "bundled"
        } else {
            return (nil, JSONRPCError(code: -32602, message:
                "No script named '\(name)'. script.list shows what is saved and what ships built in", data: nil))
        }

        let m = ZhangduoScriptStore.meta(code)
        let bundle = ZhangduoScriptStore.schemaBundle(name: name, code: code)
        var out: [String: JSONValue] = [
            "name": .string(name),
            "source": .string(source),
            "routes": .array((m.routes.isEmpty ? ["default"] : m.routes).map { .string($0) }),
        ]
        if let v = ZhangduoScriptStore.version(code) { out["version"] = .string(v) }
        if let intent = m.intent { out["intent"] = .string(intent) }
        if !m.requires.isEmpty { out["requires"] = .array(m.requires.map { .string($0) }) }

        if let raw = bundle.input, let parsed = ScriptSchemaCheck.parse(raw) {
            out["input_schema"] = .string(raw)
            out["input_params"] = .array(ScriptSchemaCheck.propertyNames(parsed).map { .string($0) })
            out["input_required"] = .array(ScriptSchemaCheck.requiredNames(parsed).map { .string($0) })
            out["args_example"] = .object(ScriptSchemaCheck.exampleArgs(parsed))
            out["enforced"] = .bool(true)
        } else {
            out["enforced"] = .bool(false)
            out["input_note"] = .string(bundle.input == nil
                ? "This script declares no input_schema, so script.run passes args through untouched."
                : "input_schema does not parse as a JSON object, so it is reported but not enforced. Re-save it with script.save{name, input_schema}.")
            if let raw = bundle.input { out["input_schema_raw"] = .string(raw) }
        }

        if let raw = bundle.output {
            out["output_schema"] = .string(raw)
            if let parsed = ScriptSchemaCheck.parse(raw) {
                out["output_required"] = .array(ScriptSchemaCheck.requiredNames(parsed).map { .string($0) })
            }
        }
        out["note"] = .string("enforced:true means script.run checks args against input_schema before the script starts and fills in declared defaults — a wrong argument is refused instead of passed through. zd.emit() collects events; zd.remaining_ms() reports the budget left.")
        return (out, nil)
    }

    func scriptRun(_ cmd: ActionCommand) -> ([String: JSONValue]?, JSONRPCError?) {
        let t0 = Date().timeIntervalSinceReferenceDate
        let p = cmd.rawParams ?? [:]
        let inlineRaw = p["code"]?.stringValue ?? ""
        let inline = inlineRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let requested = p["name"]?.stringValue ?? cmd.text ?? ""
        // budget_ms 与 timeout_ms 同义（action 模型用前者，和 Runner 的 rpc budget 一个口径）。
        // 两个都给时取更紧的那个：预算只能被收窄，不能被撑大。
        let requestedBudget = [p["timeout_ms"]?.doubleValue, p["budget_ms"]?.doubleValue]
            .compactMap { $0 }.min() ?? 20_000
        let timeoutMs = min(max(requestedBudget, 500), 120_000)
        let maxCalls = min(max(p["max_calls"]?.intValue ?? 120, 1), 600)

        var code: String
        var source = "inline"
        var name = "(inline)"
        if !inline.isEmpty {
            code = inlineRaw
        } else {
            guard let clean = ZhangduoScriptStore.sanitize(requested) else {
                return (nil, JSONRPCError(code: -32602, message:
                    "script.run needs either code:\"...\" or name:\"<saved or bundled script>\". "
                    + "script.list shows the names.", data: nil))
            }
            name = clean
            if let saved = try? String(contentsOf: ZhangduoScriptStore.path(clean), encoding: .utf8) {
                code = saved
                source = "local"
            } else if let built = ZhangduoScriptStore.builtin[clean] {
                code = built
                source = "bundled"
            } else {
                return (nil, JSONRPCError(code: -32602, message:
                    "No script named '\(clean)'. script.list shows what is installed.", data: nil))
            }
        }

        // 双路线：脚本自己声明支持哪几条（头注释 @routes），调用方指定走哪条。
        // 声明里没有的 route 直接拒——静默回退到默认路线，会让人以为走的是另一条，
        // 然后拿另一条的速度去判断这条路。
        let scriptMeta = ZhangduoScriptStore.meta(code)
        let declaredRoutes = scriptMeta.routes
        let requestedRoute = (p["route"]?.stringValue ?? "")
            .trimmingCharacters(in: .whitespaces).lowercased()
        let route: String
        if declaredRoutes.isEmpty {
            if !requestedRoute.isEmpty, requestedRoute != "default" {
                return (nil, JSONRPCError(code: -32602, message:
                    "This script declares no routes, so it cannot run as '\(requestedRoute)'. "
                    + "Declare them in its header: // @routes fast, ai", data: nil))
            }
            route = "default"
        } else if requestedRoute.isEmpty {
            route = declaredRoutes[0]
        } else if declaredRoutes.contains(requestedRoute) {
            route = requestedRoute
        } else {
            return (nil, JSONRPCError(code: -32602, message:
                "Route '\(requestedRoute)' is not one this script declares. Declared: "
                + declaredRoutes.joined(separator: ", "), data: nil))
        }

        // action 模型：声明了 input_schema 就在脚本启动前校验，并把声明的默认值填进去。
        // 这是「参数不靠猜」唯一真正生效的地方——写在文档里没人看，拒一次就记住了。
        let schemaBundle = ZhangduoScriptStore.schemaBundle(name: name, code: code)
        let parsedInputSchema = schemaBundle.input.flatMap { ScriptSchemaCheck.parse($0) }
        var contractArgs: [String: Any] = [:]
        var defaultsApplied: [String] = []
        if let schema = parsedInputSchema {
            var given: [String: Any] = [:]
            if let d = p["args"]?.toAny() as? [String: Any] {
                given = d
            } else if let scalar = p["args"]?.toAny() {
                given["value"] = scalar
            }
            let outcome = ScriptSchemaCheck.coerce(given, schema: schema)
            if !outcome.errors.isEmpty {
                return (nil, JSONRPCError(code: -32602, message:
                    "args do not match this script's input_schema: "
                    + outcome.errors.joined(separator: "; ")
                    + ". script.schema{name: " + name + "} returns the full contract and an example.",
                    data: nil))
            }
            contractArgs = outcome.args
            defaultsApplied = outcome.filled
        }

        ZhangduoScriptStore.runs += 1
        let runNo = ZhangduoScriptStore.runs

        guard let ctx = JSContext() else {
            return (nil, .serverError("JavaScriptCore refused to start a context."))
        }
        var jsError: String?
        ctx.exceptionHandler = { _, exc in
            if let e = exc { jsError = e.toString() ?? "unknown JavaScript error" }
        }

        // 调用计数与截止时间都卡在桥接上：脚本的耗时基本都在设备调用里，
        // 每次调用前检查一次就够，不需要额外的看门狗线程。
        var calls = 0
        var lastMethod = ""
        // 脚本可以在中途回头问调用方要参数，但只许问一次：问第二次就是设计问题
        // （该由调用方一次把 args 给全），而不是让脚本和调用方互相等。
        var askedForParams = false
        // zd.emit() 攒起来的中间结果：一次 RPC 内累积，结束后整包返回。
        // 不做逐条推送——RPC 是一问一答，硬做流式只是多一层假象。
        var events: [JSONValue] = []
        let budgetClock = Date().timeIntervalSinceReferenceDate

        let bridge: @convention(block) (String, JSValue) -> JSValue = { method, params in
            if method == "__request" {
                if askedForParams {
                    ctx.exception = JSValue(newErrorFromMessage:
                        "request() may be called only once per run", in: ctx)
                    return JSValue(undefinedIn: ctx) ?? JSValue()
                }
                askedForParams = true
                var ask: [String: Any] = [:]
                if !params.isUndefined, !params.isNull, let d = params.toDictionary() {
                    for (k, v) in d { ask[String(describing: k)] = v }
                }
                let encoded = (try? JSONSerialization.data(withJSONObject: ask, options: [.sortedKeys]))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                ctx.exception = JSValue(newErrorFromMessage: "__NEED_PARAMS__" + encoded, in: ctx)
                return JSValue(undefinedIn: ctx) ?? JSValue()
            }
            if method == "__emit" {
                // 中间结果不占调用预算：它不是对设备的操作，是脚本自己的旁白。
                if events.count < 400 {
                    if let any = params.toObject() {
                        events.append(ZhangduoScriptStore.jsonValue(any))
                    } else if let s = params.toString() {
                        events.append(.string(s))
                    }
                }
                return JSValue(undefinedIn: ctx) ?? JSValue()
            }
            if method == "__remaining" {
                let spentMs = (Date().timeIntervalSinceReferenceDate - budgetClock) * 1000
                return JSValue(double: max(0, timeoutMs - spentMs), in: ctx) ?? JSValue()
            }
            calls += 1
            lastMethod = method
            if calls > maxCalls {
                ctx.exception = JSValue(newErrorFromMessage:
                    "script stopped after \(maxCalls) device calls (raise max_calls if this is intended)",
                    in: ctx)
                return JSValue(undefinedIn: ctx) ?? JSValue()
            }
            let elapsed = (Date().timeIntervalSinceReferenceDate - t0) * 1000
            if elapsed > timeoutMs {
                ctx.exception = JSValue(newErrorFromMessage:
                    "script stopped: \(Int(elapsed))ms spent, past the \(Int(timeoutMs))ms budget "
                    + "(raise timeout_ms if this is intended)", in: ctx)
                return JSValue(undefinedIn: ctx) ?? JSValue()
            }
            if ZhangduoScriptStore.denied.contains(method) {
                ctx.exception = JSValue(newErrorFromMessage:
                    "\(method) is not available to scripts", in: ctx)
                return JSValue(undefinedIn: ctx) ?? JSValue()
            }
            guard ZhangduoScriptStore.callable.contains(method) else {
                ctx.exception = JSValue(newErrorFromMessage:
                    "unknown method '\(method)' — script.list lists what a script may call", in: ctx)
                return JSValue(undefinedIn: ctx) ?? JSValue()
            }
            var dict: [String: JSONValue] = [:]
            if !params.isUndefined, !params.isNull, let d = params.toDictionary() {
                for (k, v) in d { dict[String(describing: k)] = ZhangduoScriptStore.jsonValue(v) }
            }
            let (out, err) = self.dispatch(method: method, params: dict.isEmpty ? nil : dict)
            if let err = err {
                ctx.exception = JSValue(newErrorFromMessage: "\(method): \(err.message)", in: ctx)
                return JSValue(undefinedIn: ctx) ?? JSValue()
            }
            guard let out = out else { return JSValue(nullIn: ctx) ?? JSValue() }
            var any: [String: Any] = [:]
            for (k, v) in out { any[k] = v.toAny() }
            return JSValue(object: any, in: ctx) ?? JSValue()
        }
        ctx.setObject(unsafeBitCast(bridge, to: AnyObject.self),
                      forKeyedSubscript: "__zd" as NSString)

        // zd 按白名单现生成，脚本摸不到名单外的方法。
        let namesJSON = "[" + ZhangduoScriptStore.callable.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        let bootstrap = """
        var __out = [];
        function __log() {
          var a = [];
          for (var i = 0; i < arguments.length; i++) {
            var v = arguments[i];
            a.push(typeof v === 'string' ? v : JSON.stringify(v));
          }
          __out.push(a.join(' '));
        }
        var console = { log: __log, info: __log, warn: __log, error: __log, debug: __log };
        var zd = {};
        var __names = \(namesJSON);
        for (var i = 0; i < __names.length; i++) {
          (function (n) {
            var fn = function (params) { return __zd(n, params); };
            zd[n] = fn;
            var alias = n.replace(/\\./g, '_');
            if (!zd[alias]) { zd[alias] = fn; }
          })(__names[i]);
        }
        zd.log = __log;
        zd.request = function (what) { return __zd('__request', what); };
        zd.emit = function (v) { return __zd('__emit', v); };
        zd.remaining_ms = function () { return __zd('__remaining', null); };
        zd.cancelled = function () { return __zd('__remaining', null) <= 0; };
        zd.route = "\(route)";
        """
        _ = ctx.evaluateScript(bootstrap)
        if let e = jsError {
            return (nil, .serverError("Script runtime did not start: \(e)"))
        }

        _ = ctx.evaluateScript(code)
        if let e = jsError {
            ZhangduoScriptStore.record(name: name, route: route,
                ms: (Date().timeIntervalSinceReferenceDate - t0) * 1000, ok: false)
            return (scriptFailure(name: name, source: source, code: code, error: e,
                                  logs: [], calls: calls, lastMethod: lastMethod,
                                  t0: t0, runNo: runNo), nil)
        }

        var entry = ctx.objectForKeyedSubscript("run")
        if entry == nil || (entry?.isUndefined ?? true) {
            entry = ctx.objectForKeyedSubscript("main")
        }
        guard let fn = entry, !fn.isUndefined else {
            return (nil, JSONRPCError(code: -32602, message:
                "The script must define function run(zd, args).", data: nil))
        }

        // route 落到 args 上：脚本里写 args.route 就能分支，不写就是默认那条。
        var argsDict: [String: Any]
        if parsedInputSchema != nil {
            // 契约已经填过默认值、校验过类型，直接用它的结果，不再拿原始 args。
            argsDict = contractArgs
        } else {
            argsDict = [:]
            if let given = p["args"]?.toAny() as? [String: Any] {
                argsDict = given
            } else if let scalar = p["args"]?.toAny() {
                argsDict["value"] = scalar
            }
        }
        argsDict["route"] = route
        let rawArgs: Any = argsDict
        let argsValue = JSValue(object: rawArgs, in: ctx) ?? JSValue()
        let zdObject = ctx.objectForKeyedSubscript("zd") ?? JSValue()
        let result = fn.call(withArguments: [zdObject, argsValue])
        let logs = (ctx.objectForKeyedSubscript("__out")?.toArray() as? [Any])?
            .map { String(describing: $0) } ?? []

        // 脚本中途要参数：这不是失败，是一次转身。调用方把 args 补齐再跑一次的
        // 成本，远低于让脚本靠猜。
        if let e = jsError, e.hasPrefix("__NEED_PARAMS__") {
            let tail = String(e.dropFirst("__NEED_PARAMS__".count))
            let ask = (try? JSONDecoder().decode(JSONValue.self, from: Data(tail.utf8))) ?? .null
            let spent = ((Date().timeIntervalSinceReferenceDate - t0) * 1000).rounded()
            ZhangduoScriptStore.record(name: name, route: route, ms: spent, ok: false)
            iCTRLUITests.logBuffer.append("📜 script.run \(name) [\(route)] asked for params")
            return ([
                "ok": .bool(false),
                "name": .string(name),
                "route": .string(route),
                "need_params": ask,
                "run": .int(runNo),
                "calls": .int(calls),
                "logs": .array(logs.map { .string($0) }),
                "total_ms": .double(spent),
                "hint": .string("The script asked for parameters. Call script.run again with args filled in; "
                    + "a script turns around once, not in a loop."),
            ], nil)
        }

        if let e = jsError {
            ZhangduoScriptStore.record(name: name, route: route,
                ms: (Date().timeIntervalSinceReferenceDate - t0) * 1000, ok: false)
            return (scriptFailure(name: name, source: source, code: code, error: e,
                                  logs: logs, calls: calls, lastMethod: lastMethod,
                                  t0: t0, runNo: runNo), nil)
        }

        let totalMs = ((Date().timeIntervalSinceReferenceDate - t0) * 1000).rounded()
        ZhangduoScriptStore.record(name: name, route: route, ms: totalMs, ok: true)
        iCTRLUITests.logBuffer.append(
            "📜 script.run \(name) [\(source)/\(route)] calls=\(calls) \(Int(totalMs))ms")

        var out: [String: JSONValue] = [
            "ok": .bool(true),
            "name": .string(name),
            "source": .string(source),
            "run": .int(runNo),
            "calls": .int(calls),
            "logs": .array(logs.map { .string($0) }),
            "total_ms": .double(totalMs),
            "budget_ms": .double(timeoutMs),
            "sha256": .string(ZhangduoScriptStore.shortSHA(code)),
            "route": .string(route),
        ]
        if let v = ZhangduoScriptStore.version(code) { out["version"] = .string(v) }
        if !declaredRoutes.isEmpty {
            out["routes"] = .array(declaredRoutes.map { .string($0) })
        }
        if let intent = scriptMeta.intent { out["intent"] = .string(intent) }
        if parsedInputSchema != nil { out["args_checked"] = .bool(true) }
        if !defaultsApplied.isEmpty {
            out["defaults_applied"] = .array(defaultsApplied.map { .string($0) })
        }
        if !events.isEmpty {
            out["events"] = .array(events)
            out["events_count"] = .int(events.count)
        }
        if let note = scriptMeta.fast, route == "fast" { out["fast_note"] = .string(note) }
        if let r = result, !r.isUndefined {
            if let any = r.toObject() { out["result"] = ZhangduoScriptStore.jsonValue(any) }
            else if let s = r.toString() { out["result"] = .string(s) }
            else { out["result"] = .null }
        } else {
            out["result"] = .null
        }
        return (out, nil)
    }

    /// 脚本失败也要给足定位信息：错误、打到第几次调用、脚本自己的日志——
    /// 否则"脚本挂了"就只是一句话，没法查。
    private func scriptFailure(name: String, source: String, code: String, error: String,
                               logs: [Any], calls: Int, lastMethod: String,
                               t0: TimeInterval, runNo: Int) -> [String: JSONValue] {
        let totalMs = ((Date().timeIntervalSinceReferenceDate - t0) * 1000).rounded()
        iCTRLUITests.logBuffer.append("📜 ✗ script.run \(name) \(error.prefix(120))")
        var out: [String: JSONValue] = [
            "ok": .bool(false),
            "name": .string(name),
            "source": .string(source),
            "run": .int(runNo),
            "error": .string(error),
            "calls": .int(calls),
            "last_method": .string(lastMethod),
            "logs": .array(logs.map { .string(String(describing: $0)) }),
            "total_ms": .double(totalMs),
            "sha256": .string(ZhangduoScriptStore.shortSHA(code)),
            "hint": .string(
                "The script threw. last_method is the device call it was in — narrow it down by "
                + "running a shorter snippet through script.run{code}. A saved script is not modified "
                + "by a failure; the next run reads the same file."),
        ]
        if let v = ZhangduoScriptStore.version(code) { out["version"] = .string(v) }
        return out
    }
}
