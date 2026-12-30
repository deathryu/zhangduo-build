import Foundation
import SwiftUI

/// One tunable. The console builds its rows from `ZDParamStore.all` and every
/// reader goes through `ZDParamStore`, so adding a parameter is one line in
/// that list: the panel grows by itself, the value is live on the next run, and
/// nothing has to be rebuilt into the UI.
///
/// This is scaffolding, not magic. It removes the *reinstall* for anything that
/// is already a parameter — thresholds, waits, offsets, step order, timeouts.
/// A new parameter still needs the code that consumes it to exist, which is a
/// rebuild. What it buys is that after this build, tuning stops needing one.
enum ZDParamKind {
    case toggle
    case int
    case double
    case text
}

struct ZDParamSpec: Identifiable {
    let key: String
    let group: String
    let title: String
    let kind: ZDParamKind
    var note: String? = nil
    var intRange: ClosedRange<Int>? = nil
    var intStep: Int = 1
    var doubleRange: ClosedRange<Double>? = nil
    var defBool: Bool = false
    var defInt: Int = 0
    var defDouble: Double = 0
    var defText: String = ""

    var id: String { key }

    static func toggle(_ key: String, _ group: String, _ title: String,
                       _ def: Bool = true, note: String? = nil) -> ZDParamSpec {
        ZDParamSpec(key: key, group: group, title: title, kind: .toggle,
                    note: note, defBool: def)
    }

    static func int(_ key: String, _ group: String, _ title: String, _ def: Int,
                    _ range: ClosedRange<Int>, step: Int = 1,
                    note: String? = nil) -> ZDParamSpec {
        ZDParamSpec(key: key, group: group, title: title, kind: .int,
                    note: note, intRange: range, intStep: step, defInt: def)
    }

    static func double(_ key: String, _ group: String, _ title: String, _ def: Double,
                       _ range: ClosedRange<Double>, note: String? = nil) -> ZDParamSpec {
        ZDParamSpec(key: key, group: group, title: title, kind: .double,
                    note: note, doubleRange: range, defDouble: def)
    }

    static func text(_ key: String, _ group: String, _ title: String, _ def: String,
                     note: String? = nil) -> ZDParamSpec {
        ZDParamSpec(key: key, group: group, title: title, kind: .text,
                    note: note, defText: def)
    }
}

enum ZDParamGroup {
    static let read = "读屏"
    static let flow = "端到端"
    static let channel = "通道探测"
    static let m2 = "M2 / RSD（预留）"
    static let order = [read, flow, channel, m2]
}

enum ZDParamStore {
    /// The one list. Adding a parameter here is all it takes to get a control.
    static let all: [ZDParamSpec] = [
        // ── 读屏 ────────────────────────────────────────────────────────
        .text("read_bundle_id", ZDParamGroup.read, "bundle_id", "com.apple.springboard",
              note: "读屏目标进程。主屏是 com.apple.springboard。"),
        .int("read_max_depth", ZDParamGroup.read, "max_depth", 12, 4...40,
             note: "往下读几层。"),
        .int("read_max_elements", ZDParamGroup.read, "max_elements", 400, 100...4000,
             step: 100, note: "一次最多返回多少节点。"),
        .int("read_max_children", ZDParamGroup.read, "max_children", 0, 0...2000,
             step: 50, note: "0 = 交给 Runner 自己定（SpringBoard 用 50）。1.0.6 试过 800，返回的是只剩 4 个节点的树。"),
        .int("read_min_nodes", ZDParamGroup.read, "节点下限（低于则重取）", 12, 0...60),
        .int("read_attempts", ZDParamGroup.read, "最多读几次", 2, 1...4),
        .int("read_settle_ms", ZDParamGroup.read, "读前等待 ms", 500, 0...3000, step: 100),
        .int("read_retry_ms", ZDParamGroup.read, "重试等待 ms", 1200, 0...5000, step: 100),
        .toggle("read_bounded", ZDParamGroup.read, "bounded 取树", true,
                note: "关掉走全量快照，慢，但是另一条独立通道。"),
        .toggle("read_visible_only", ZDParamGroup.read, "只读屏幕内（visible_only）", false),
        .toggle("read_skip_probes", ZDParamGroup.read, "跳过 scroll_position / keyboard 探测", true),
        .toggle("read_probe_ax", ZDParamGroup.read, "读屏自检（探目标与图标查询）", false),
        .toggle("read_dump_source", ZDParamGroup.read, "结果里附读屏原文", false,
                note: "最多 2500 字，单列一步显示。"),
        .text("read_ocr_mode", ZDParamGroup.read, "OCR 读屏模式", "auto",
              note: "auto = 主屏或树里没内容时才 OCR；always = 每次都 OCR；never = 不 OCR。"),
        .double("read_icon_offset", ZDParamGroup.read, "图标在文字上方 pt", 45, 0...200,
                note: "点 OCR 到的文字时上移这么多，落到图标本体。"),
        .toggle("read_guard_home", ZDParamGroup.read, "主屏定位护栏", true,
                note: "主屏只接受 App 名长度的短标签，避免把控制台句子当可点元素。"),
        .int("read_guard_max_len", ZDParamGroup.read, "护栏标签长度上限", 12, 4...40),
        .text("read_pool", ZDParamGroup.read, "候选池来源", "auto",
              note: "auto = 无障碍 + OCR 一起；ocr = 只用 OCR 文本（主屏无障碍是空壳时，池子最干净）；ax = 只用无障碍。"),

        // ── 端到端 ──────────────────────────────────────────────────────
        .toggle("flow_skip_home", ZDParamGroup.flow, "跳过 回主屏", false),
        .toggle("flow_skip_read", ZDParamGroup.flow, "跳过 读屏", false),
        .toggle("flow_skip_locate", ZDParamGroup.flow, "跳过 定位", false),
        .toggle("flow_skip_tap", ZDParamGroup.flow, "跳过 点击", false),
        .toggle("flow_skip_dim", ZDParamGroup.flow, "跳过 压暗", false),
        .toggle("flow_skip_keepawake", ZDParamGroup.flow, "跳过 常亮", false),
        .toggle("flow_skip_restore", ZDParamGroup.flow, "跳过 恢复", false,
                note: "⚠️ 打开后跑完不会恢复亮度和常亮，屏幕会留在压暗状态。"),
        .double("flow_status_bar_bottom", ZDParamGroup.flow, "状态栏下沿 pt", 80, 0...200,
                note: "低于这条线的元素不参与定位。"),
        .int("flow_home_settle_ms", ZDParamGroup.flow, "回主屏后等待 ms", 700, 0...3000, step: 100),
        .toggle("flow_home_verify", ZDParamGroup.flow, "回主屏后校验前台", true,
                note: "回主屏后实测前台是不是真的 SpringBoard；不是就再切一次，仍不是则这一步报失败、不再往下读。"),
        .toggle("flow_bg_task", ZDParamGroup.flow, "后台任务保活", true,
                note: "回主屏会把掌舵送到后台，iOS 随后冻结它，发往 Runner 的请求要等 App 被唤醒才发得出去"
                    + "（实测 48s／84s／143s，跳过回主屏只有 0.9s）。打开后整个流程跑在 beginBackgroundTask 额度内。"),
        .int("flow_bg_warn_ms", ZDParamGroup.flow, "后台额度告警 ms", 25000, 3000...60000, step: 1000,
             note: "读屏那步报出的剩余后台额度低于这个值就在控制台标出警告。额度由系统给，App 指定不了，这里只影响提示。"),

        // ── 通道探测 ────────────────────────────────────────────────────
        .int("chan_silent_ms", ZDParamGroup.channel, "连上后等多久算 silent ms", 1500, 200...8000,
             step: 100, note: "49152 判定用：连上但这么久没有主动数据，判 .silent。"),
        .int("chan_connect_ms", ZDParamGroup.channel, "连接超时 ms", 2500, 300...10000, step: 100),

        // ── M2 / RSD（先存着，等 M2 实现后直接生效）────────────────────
        .toggle("m2_rsd_enabled", ZDParamGroup.m2, "启用 RSD 通道", false,
                note: "M2 未实现，现在无效果。RSD 的 TLS 握手要主机侧配对私钥，App 内做不到——这条要走通得先解决那个前提。"),
        .text("m2_rsd_host", ZDParamGroup.m2, "RSD host", "127.0.0.1"),
        .int("m2_rsd_port", ZDParamGroup.m2, "RSD port", 49152, 1...65535),
        .int("m2_rsd_handshake_ms", ZDParamGroup.m2, "握手超时 ms", 3000, 500...20000, step: 500)
    ]

    private static func spec(_ key: String) -> ZDParamSpec? {
        all.first { $0.key == key }
    }

    private static var defaults: UserDefaults { UserDefaults.standard }

    static func groups() -> [String] {
        ZDParamGroup.order.filter { g in all.contains { $0.group == g } }
    }

    static func specs(in group: String) -> [ZDParamSpec] {
        all.filter { $0.group == group }
    }

    static func isDefault(_ key: String) -> Bool {
        defaults.object(forKey: key) == nil
    }

    static func bool(_ key: String) -> Bool {
        guard let s = spec(key) else { return false }
        return defaults.object(forKey: key) == nil ? s.defBool : defaults.bool(forKey: key)
    }

    static func int(_ key: String) -> Int {
        guard let s = spec(key) else { return 0 }
        return defaults.object(forKey: key) == nil ? s.defInt : defaults.integer(forKey: key)
    }

    static func double(_ key: String) -> Double {
        guard let s = spec(key) else { return 0 }
        return defaults.object(forKey: key) == nil ? s.defDouble : defaults.double(forKey: key)
    }

    static func string(_ key: String) -> String {
        guard let s = spec(key) else { return "" }
        return defaults.string(forKey: key) ?? s.defText
    }

    static func set(_ key: String, _ value: Bool) { defaults.set(value, forKey: key) }
    static func set(_ key: String, _ value: Int) { defaults.set(value, forKey: key) }
    static func set(_ key: String, _ value: Double) { defaults.set(value, forKey: key) }
    static func set(_ key: String, _ value: String) { defaults.set(value, forKey: key) }

    static func reset(_ key: String) { defaults.removeObject(forKey: key) }

    static func resetAll() {
        for s in all { defaults.removeObject(forKey: s.key) }
    }

    /// Everything currently differing from the default, for the run log: a
    /// result is only comparable if you know which knobs were off-default.
    static func changedSummary() -> String {
        let changed = all.filter { !isDefault($0.key) }.map { s -> String in
            switch s.kind {
            case .toggle: return "\(s.key)=\(bool(s.key) ? 1 : 0)"
            case .int: return "\(s.key)=\(int(s.key))"
            case .double: return "\(s.key)=\(String(format: "%.1f", double(s.key)))"
            case .text: return "\(s.key)=\(string(s.key))"
            }
        }
        return changed.isEmpty ? "全默认" : changed.joined(separator: " ")
    }
}

/// A row generated from one spec: the panel never lists parameters by hand.
///
/// Local @State, written through on every change, rather than a computed Binding
/// that reads UserDefaults: SwiftUI cannot see a change behind a getter, so the
/// Stepper's label would print a value that never moved.
struct ZDParamRow: View {
    let spec: ZDParamSpec
    @State private var boolValue = false
    @State private var intValue = 0
    @State private var doubleValue = 0.0
    @State private var textValue = ""

    var body: some View {
        Group {
            switch spec.kind {
            case .toggle:
                Toggle(spec.title, isOn: $boolValue)
                    .onChange(of: boolValue) { ZDParamStore.set(spec.key, $0) }
            case .int:
                Stepper(value: $intValue, in: spec.intRange ?? 0...10000, step: spec.intStep) {
                    title("\(spec.title)：\(intValue)")
                }
                .onChange(of: intValue) { ZDParamStore.set(spec.key, $0) }
            case .double:
                HStack {
                    title(spec.title)
                    Spacer()
                    TextField("0", value: $doubleValue, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 72)
                        .onChange(of: doubleValue) { ZDParamStore.set(spec.key, $0) }
                }
            case .text:
                VStack(alignment: .leading, spacing: 2) {
                    TextField(spec.title, text: $textValue)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .font(.footnote.monospaced())
                        .onChange(of: textValue) { ZDParamStore.set(spec.key, $0) }
                    if let note = spec.note {
                        Text(note).font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
        }
        // Every expanded group reads the store afresh: the store outlives the
        // view, and a value changed elsewhere (reset) must not stay stale here.
        .onAppear(perform: loadFromStore)
    }

    private func loadFromStore() {
        boolValue = ZDParamStore.bool(spec.key)
        intValue = ZDParamStore.int(spec.key)
        doubleValue = ZDParamStore.double(spec.key)
        textValue = ZDParamStore.string(spec.key)
    }

    @ViewBuilder
    private func title(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text)
            if let note = spec.note {
                Text(note).font(.caption2).foregroundColor(.secondary)
            }
        }
    }
}
