import Foundation

/// The wire contract between the console (this app) and the runner process.
///
/// The strings here are not invented: every name below is what the runner's
/// `GET /schema` advertises and what M0 verification already exercised
/// (`device_info`, `page_source`, `tap`, `home`, `screenshot`) plus the M1
/// additions (`set_brightness`, `get_brightness`, `set_idle_timer`,
/// `pasteboard_get`). Keeping them in one place means a typo shows up as a
/// compile error instead of a `-32601 Method does not exist` at runtime.
enum ZD {
    enum Method {
        static let deviceInfo = "device_info"
        static let pageSource = "page_source"
        static let tap = "tap"
        static let home = "home"
        /// Bring a named app to the front. Used when the Home press lands late:
        /// activating SpringBoard is a normal foreground switch and does not
        /// depend on button synthesis.
        static let activateApp = "activate_app"
        static let screenshot = "screenshot"
        static let setBrightness = "set_brightness"
        static let getBrightness = "get_brightness"
        static let setIdleTimer = "set_idle_timer"
        static let pasteboardGet = "pasteboard_get"
    }

    enum Param {
        static let brightness = "brightness"
        static let disabled = "disabled"
        static let x = "x"
        static let y = "y"
        static let maxDepth = "max_depth"
        static let maxElements = "max_elements"
        static let bundleId = "bundle_id"
        static let maxChildren = "max_children"
        static let visibleOnly = "visible_only"
        static let skipProbes = "skip_probes"
        static let minNodes = "min_nodes"
        static let bounded = "bounded"
        static let probeAX = "probe_ax"
    }

    /// The home screen's own process: what `home` leaves in front, and the one
    /// app that is always readable there. The runner resolves it too, but on
    /// iOS 27 that resolution can come back empty — so the console names it.
    static let springBoard = "com.apple.springboard"

    /// Everything one read needs, adjustable at runtime.
    ///
    /// Six builds went into guessing these one at a time — the child cap, the
    /// depth, the retry count, the waits, whether the optional probes run — and
    /// each guess cost a CI run, three IPAs and a reinstall. They are plain
    /// request parameters, so they belong in the console, not in the binary.
    /// Stored in UserDefaults under `read_*`; the console's 「读屏调参」 section
    /// writes them through @AppStorage and the flow reads them per run.
    struct ReadConfig {
        var bundleId = ZD.springBoard
        var maxDepth = 12
        var maxElements = 400
        /// 0 = let the runner decide (it pins 50 for SpringBoard).
        var maxChildren = 0
        /// Fewer nodes than this is a suspect tree: fetch again, keep the larger.
        var minNodes = 12
        /// How many times one read may ask. 1 disables the retry entirely.
        var attempts = 2
        var settleMs = 500
        var retryMs = 1200
        var visibleOnly = false
        var skipProbes = true
        var dumpSource = false
        /// false = full snapshot path (the other side of the bounded trade).
        var bounded = true
        /// Measure the target after reading it (exists / state / windows /
        /// icon query) and report the numbers. A diagnostic, not a read.
        var probeAX = false
        /// How far above an OCR label the icon sits, in points. The home
        /// screen's label is under its icon; tapping the text does nothing.
        var iconTapOffset = 45.0

        static func load(_ defaults: UserDefaults = .standard) -> ReadConfig {
            var c = ReadConfig()
            if let bid = defaults.string(forKey: "read_bundle_id"), !bid.isEmpty { c.bundleId = bid }
            func number(_ key: String, _ fallback: Int) -> Int {
                defaults.object(forKey: key) == nil ? fallback : defaults.integer(forKey: key)
            }
            c.maxDepth = number("read_max_depth", c.maxDepth)
            c.maxElements = number("read_max_elements", c.maxElements)
            c.maxChildren = number("read_max_children", c.maxChildren)
            c.minNodes = number("read_min_nodes", c.minNodes)
            c.attempts = number("read_attempts", c.attempts)
            c.settleMs = number("read_settle_ms", c.settleMs)
            c.retryMs = number("read_retry_ms", c.retryMs)
            if defaults.object(forKey: "read_visible_only") != nil {
                c.visibleOnly = defaults.bool(forKey: "read_visible_only")
            }
            if defaults.object(forKey: "read_skip_probes") != nil {
                c.skipProbes = defaults.bool(forKey: "read_skip_probes")
            }
            if defaults.object(forKey: "read_dump_source") != nil {
                c.dumpSource = defaults.bool(forKey: "read_dump_source")
            }
            if defaults.object(forKey: "read_bounded") != nil {
                c.bounded = defaults.bool(forKey: "read_bounded")
            }
            if defaults.object(forKey: "read_probe_ax") != nil {
                c.probeAX = defaults.bool(forKey: "read_probe_ax")
            }
            if defaults.object(forKey: "read_icon_offset") != nil {
                c.iconTapOffset = defaults.double(forKey: "read_icon_offset")
            }
            return c
        }
    }

    /// Where a capability was actually served from. The console prefers the
    /// host process for anything the host can do itself (it is the app in
    /// front, and M0 proved both brightness and keep-awake work there); the
    /// runner is the backend for everything that needs XCTest.
    enum Backend: String {
        case host = "宿主 App"
        case runner = "Runner RPC"
    }

    struct Outcome {
        var ok: Bool
        var backend: Backend
        var summary: String
        var detail: [String: Any] = [:]

        /// Named `pass`/`fail` rather than `ok`/`failed`: the struct already has
        /// an `ok` property and a same-named static factory invites ambiguity at
        /// every call site.
        static func pass(_ summary: String, backend: Backend = .host, detail: [String: Any] = [:]) -> Outcome {
            Outcome(ok: true, backend: backend, summary: summary, detail: detail)
        }

        static func fail(_ summary: String, backend: Backend, detail: [String: Any] = [:]) -> Outcome {
            Outcome(ok: false, backend: backend, summary: summary, detail: detail)
        }
    }

    /// Human-readable form of a runner call failure. The runner's own messages
    /// are already written for a reader ("tokens are preserved so no re-auth is
    /// needed"), so they are passed through rather than re-worded.
    static func describe(_ error: Error) -> String {
        if let failure = error as? RunnerClient.Failure {
            switch failure {
            case .notRunning:
                return "Runner 未运行：先在设置页点「启动 Runner」（端口 8210），再试。"
            case .notPaired:
                return "尚未配对：点「配对」后手机会弹授权请求，长按允许。"
            case .keyRejected:
                return "凭证被拒绝：Runner 重启后旧 key 失效，重新配对即可。"
            case .pairDenied:
                return "配对被拒绝：手机上点了拒绝。"
            case let .pairUnavailable(retryAfter, busy):
                return busy
                    ? "Runner 忙（另一次配对进行中），约 \(Int(retryAfter)) 秒后重试。"
                    : "配对暂不可用，约 \(Int(retryAfter)) 秒后重试。"
            case .server(let message):
                return "Runner 返回错误：\(message)"
            }
        }
        return error.localizedDescription
    }
}

// MARK: - Reading loosely-typed runner replies

extension Dictionary where Key == String, Value == Any {
    func zdDouble(_ key: String) -> Double? {
        if let v = self[key] as? Double { return v }
        if let v = self[key] as? Int { return Double(v) }
        if let v = self[key] as? NSNumber { return v.doubleValue }
        return nil
    }

    func zdString(_ key: String) -> String? {
        self[key] as? String
    }

    func zdInt(_ key: String) -> Int? {
        if let v = self[key] as? Int { return v }
        if let v = self[key] as? Double { return Int(v) }
        if let v = self[key] as? NSNumber { return v.intValue }
        return nil
    }

    func zdBool(_ key: String) -> Bool? {
        self[key] as? Bool
    }
}

/// Minimal search over `page_source` replies.
///
/// The tree shape is the runner's business and has changed before (elements
/// under `elements`, `tree`, or nested `children`), so nothing here assumes a
/// fixed layout: walk every dictionary/array once and take the first node whose
/// label/name/value matches, then read its coordinates whatever key they use.
enum ZDTree {
    struct Hit {
        var label: String
        var x: Double
        var y: Double
        var source: [String: Any]
        /// What page_source printed as the element type ("Icon", "Button",
        /// "StaticText"…). Defaulted so every existing Hit(...) stays valid.
        var type: String = ""
        var identifier: String = ""
    }

    static func firstNode(label wanted: String, in value: Any) -> Hit? {
        let needle = wanted.lowercased()
        return walk(value, needle: needle, depth: 0)
    }

    static func countNodes(in value: Any) -> Int {
        count(value, depth: 0)
    }

    /// Every labelled node that has a point, in tree order. A failed locate used
    /// to say only "no such label", which reads the same whether the tree was
    /// the wrong screen or the label was merely spelled differently. Printing
    /// what was on screen answers that in one line.
    static func candidateLabels(in value: Any, limit: Int = 10) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        collect(value, depth: 0, limit: limit, seen: &seen, into: &out)
        return out
    }

    /// The same pool as `candidateLabels`, with coordinates attached: the flow
    /// picks from these when no target label is given.
    static func candidateHits(in value: Any, limit: Int = 40) -> [Hit] {
        var out: [Hit] = []
        var seen = Set<String>()
        collectHits(value, depth: 0, limit: limit, seen: &seen, into: &out)
        return out
    }

    private static func collectHits(_ value: Any, depth: Int, limit: Int,
                                    seen: inout Set<String>, into out: inout [Hit]) {
        guard depth < 64, out.count < limit else { return }
        if let dict = value as? [String: Any] {
            let label = (dict.zdString("label")
                         ?? dict.zdString("name")
                         ?? dict.zdString("text")
                         ?? dict.zdString("value")
                         ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty, label.count <= 40, let p = point(of: dict),
               seen.insert(label).inserted {
                out.append(Hit(label: label, x: p.0, y: p.1, source: dict,
                               type: (dict.zdString("type")
                                      ?? dict.zdString("element_type")
                                      ?? ""),
                               identifier: dict.zdString("identifier") ?? ""))
            }
            for key in dict.keys.sorted() {
                if let child = dict[key] {
                    collectHits(child, depth: depth + 1, limit: limit, seen: &seen, into: &out)
                }
            }
        } else if let array = value as? [Any] {
            for item in array {
                collectHits(item, depth: depth + 1, limit: limit, seen: &seen, into: &out)
            }
        }
    }

    private static func collect(_ value: Any, depth: Int, limit: Int,
                                seen: inout Set<String>, into out: inout [String]) {
        guard depth < 64, out.count < limit else { return }
        if let dict = value as? [String: Any] {
            let label = (dict.zdString("label")
                         ?? dict.zdString("name")
                         ?? dict.zdString("text")
                         ?? dict.zdString("value")
                         ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !label.isEmpty, label.count <= 24, point(of: dict) != nil,
               seen.insert(label).inserted {
                out.append(label)
            }
            for key in dict.keys.sorted() {
                if let child = dict[key] {
                    collect(child, depth: depth + 1, limit: limit, seen: &seen, into: &out)
                }
            }
        } else if let array = value as? [Any] {
            for item in array {
                collect(item, depth: depth + 1, limit: limit, seen: &seen, into: &out)
            }
        }
    }

    private static func walk(_ value: Any, needle: String, depth: Int) -> Hit? {
        guard depth < 64 else { return nil }

        if let dict = value as? [String: Any] {
            let label = (dict.zdString("label")
                         ?? dict.zdString("name")
                         ?? dict.zdString("text")
                         ?? dict.zdString("value")
                         ?? "")
            if !label.isEmpty, label.lowercased().contains(needle), let point = point(of: dict) {
                return Hit(label: label, x: point.0, y: point.1, source: dict)
            }
            for key in dict.keys.sorted() {
                if let child = dict[key], let found = walk(child, needle: needle, depth: depth + 1) {
                    return found
                }
            }
            return nil
        }

        if let array = value as? [Any] {
            for item in array {
                if let found = walk(item, needle: needle, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    /// Coordinates as the runner reports them: `frame`/`rect` as {x,y,width,height},
    /// or flat `x`/`y` (centres), or `center`/`centre` as {x,y}.
    private static func point(of dict: [String: Any]) -> (Double, Double)? {
        for key in ["frame", "rect", "bounds"] {
            if let box = dict[key] as? [String: Any],
               let x = box.zdDouble("x"), let y = box.zdDouble("y") {
                let w = box.zdDouble("width") ?? box.zdDouble("w") ?? 0
                let h = box.zdDouble("height") ?? box.zdDouble("h") ?? 0
                return (x + w / 2, y + h / 2)
            }
        }
        for key in ["center", "centre", "point"] {
            if let box = dict[key] as? [String: Any],
               let x = box.zdDouble("x"), let y = box.zdDouble("y") {
                return (x, y)
            }
        }
        if let x = dict.zdDouble("x"), let y = dict.zdDouble("y") {
            if dict.zdDouble("frame_x") != nil { return (x, y) }
            // Flat x/y on a node that also carries a size: treat as origin.
            if let w = dict.zdDouble("width") ?? dict.zdDouble("w"),
               let h = dict.zdDouble("height") ?? dict.zdDouble("h") {
                return (x + w / 2, y + h / 2)
            }
            return (x, y)
        }
        return nil
    }

    private static func count(_ value: Any, depth: Int) -> Int {
        guard depth < 64 else { return 0 }
        if let dict = value as? [String: Any] {
            var total = 1
            for key in dict.keys {
                if let child = dict[key] {
                    total += count(child, depth: depth + 1)
                }
            }
            return total
        }
        if let array = value as? [Any] {
            return array.reduce(0) { $0 + count($1, depth: depth + 1) }
        }
        return 0
    }
}
