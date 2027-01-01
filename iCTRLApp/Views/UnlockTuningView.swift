import SwiftUI

/// 解锁参数页。
///
/// 2027-01-01 老马定的口径：以后功能测试一律在 App 内调参数，不要调一下就出一个新安装包。
/// 所以上滑的起终点、按住时长、速度档这些数值不再写死在 Runner 里，而是存在
/// Runner 的 UserDefaults（键前缀 `zhangduo.cfg.unlock_`）。这一页只是
/// `config.get` / `config.set` 的可视化外壳：拖动滑块松手时发一次 `config.set`，
/// Runner 下一次 `unlock_now` 立刻按新值执行。
///
/// 因此调参既不需要重装，也不需要重新出包。
///
/// 前提：主 App 必须已经和 Runner 配对过（密钥在 Keychain 里）。
/// 没配对时这一页会明确报「连不上 Runner 或还没配对」，不会静默失败。
///
/// 稳定之后要收掉这页也很简单：删掉本文件与 SettingsView 里的那一行入口即可，
/// Runner 侧读不到值时会退回 UnlockTuning.swift 里的默认值，不会因为没配过而崩。
struct UnlockTuningView: View {
    /// Runner 的端口，默认 8210；和控制台、脚本清单页保持一致。
    @AppStorage("runnerPort") private var runnerPort = 8210

    @State private var values: [String: Double] = [:]
    @State private var status: String?
    @State private var errorText: String?
    @State private var loading = false
    @State private var busy = false
    @State private var confirmTest = false

    private var client: RunnerClient { RunnerClient(port: runnerPort) }

    var body: some View {
        List {
            if let errorText = errorText {
                Section {
                    Label {
                        Text(errorText).font(.footnote)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                    }
                }
            }
            if let status = status {
                Section {
                    Text(status)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }

            ForEach(Self.groups, id: \.title) { group in
                Section {
                    ForEach(group.knobs) { knob in
                        row(knob)
                    }
                } header: {
                    Text(group.title)
                } footer: {
                    if let note = group.footer {
                        Text(note).font(.caption2)
                    }
                }
            }

            Section {
                Button {
                    confirmTest = true
                } label: {
                    Label("锁屏并试一次解锁", systemImage: "lock.rotation")
                }
                .disabled(busy)

                Button {
                    Task { await restoreDefaults() }
                } label: {
                    Label("全部恢复默认值", systemImage: "arrow.counterclockwise")
                }
                .disabled(busy || loading)
            } footer: {
                Text("试解锁会真的把手机锁上，然后立刻上滑并输入 set_unlock_password 存过的密码。解锁完停在主屏。")
                    .font(.caption2)
            }

            Section {
                Text("这一页的数字存进 Runner 的 UserDefaults，改完下一次 unlock_now 就生效，不用重装。也可以在电脑侧直接调 RPC：config.set{\"key\":\"unlock_swipe_to_y\",\"value\":0.12}。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("解锁参数")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(loading || busy)
            }
        }
        .task { await load() }
        .confirmationDialog("会真的锁屏，然后立刻尝试解锁。手机最好拿在手上。",
                            isPresented: $confirmTest,
                            titleVisibility: .visible) {
            Button("锁屏并试解锁", role: .destructive) {
                Task { await testUnlock() }
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 单行

    @ViewBuilder
    private func row(_ knob: Knob) -> some View {
        let binding = Binding<Double>(
            get: { values[knob.key] ?? knob.def },
            set: { values[knob.key] = $0 }
        )
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(knob.title)
                    .font(.footnote)
                Spacer()
                Text(Self.display(knob, binding.wrappedValue))
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            if knob.isInt {
                Stepper("数值", value: Binding<Int>(
                    get: { Int(binding.wrappedValue.rounded()) },
                    set: { newValue in
                        values[knob.key] = Double(newValue)
                        Task { await push(knob.key, Double(newValue)) }
                    }
                ), in: Int(knob.min)...Int(knob.max))
                .labelsHidden()
            } else {
                // 只在松手时写一次：拖动过程中不发请求，免得连发几十个 config.set。
                Slider(value: binding, in: knob.min...knob.max, step: knob.step) { editing in
                    if !editing {
                        let v = values[knob.key] ?? knob.def
                        Task { await push(knob.key, v) }
                    }
                }
            }
            if let note = knob.note {
                Text(note)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private static func display(_ knob: Knob, _ v: Double) -> String {
        if knob.isInt {
            let names = knob.intNames
            let idx = Swift.min(Swift.max(Int(v.rounded()), 0), Swift.max(names.count - 1, 0))
            return names.isEmpty ? "\(Int(v.rounded()))" : names[idx]
        }
        let text = String(format: "%.2f", v)
        return knob.unit.isEmpty ? text : "\(text) \(knob.unit)"
    }

    // MARK: - RPC

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let r = try await client.call("config.get", [:] as [String: Any], timeout: 8)
            // Runner 可能把配置放在 "config" 子对象里，也可能平铺在顶层，两种都认。
            let dict = (r["config"] as? [String: Any]) ?? r
            var got: [String: Double] = [:]
            for (k, v) in dict where k.hasPrefix("unlock_") {
                if let n = v as? NSNumber {
                    got[k] = n.doubleValue
                } else if let s = v as? String, let parsed = Double(s) {
                    got[k] = parsed
                }
            }
            values = got
            errorText = got.isEmpty
                ? "Runner 没有返回任何 unlock_ 参数。要么 Runner 版本早于 1.0.48，要么它根本没连上。"
                : nil
        } catch {
            errorText = "连不上 Runner（127.0.0.1:\(runnerPort)）或还没配对：\(error.localizedDescription)"
        }
    }

    private func push(_ key: String, _ value: Double) async {
        do {
            _ = try await client.call("config.set", ["key": key, "value": value] as [String: Any], timeout: 8)
            status = "已保存 \(key) = \(String(format: "%.3f", value))"
            errorText = nil
        } catch {
            errorText = "保存 \(key) 失败：\(error.localizedDescription)"
        }
    }

    private func restoreDefaults() async {
        busy = true
        defer { busy = false }
        for knob in Self.allKnobs {
            values[knob.key] = knob.def
            do {
                _ = try await client.call("config.set", ["key": knob.key, "value": knob.def] as [String: Any], timeout: 8)
            } catch {
                errorText = "恢复到 \(knob.key) 时失败：\(error.localizedDescription)"
                return
            }
        }
        status = "已全部恢复默认值"
        errorText = nil
    }

    private func testUnlock() async {
        busy = true
        defer { busy = false }
        status = "正在锁屏…"
        do {
            _ = try await client.call("lock", [:] as [String: Any], timeout: 15)
        } catch {
            errorText = "锁屏失败：\(error.localizedDescription)"
            return
        }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        status = "正在上滑并输入密码…"
        do {
            let r = try await client.call("unlock_now", [:] as [String: Any], timeout: 25)
            let ok = (r["succeeded"] as? Bool) ?? (r["ok"] as? Bool)
            let reason = (r["reason"] as? String) ?? "-"
            let ms = (r["elapsed_ms"] as? NSNumber)?.intValue ?? -1
            let trail = (r["trail"] as? [String])?.joined(separator: "→") ?? "-"
            let swipes = (r["swipes"] as? NSNumber)?.intValue ?? -1
            status = "succeeded=\(ok.map { "\($0)" } ?? "?") reason=\(reason) elapsed=\(ms)ms swipes=\(swipes) trail=\(trail)"
            errorText = nil
        } catch {
            errorText = "unlock_now 失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 参数表

    struct Knob: Identifiable {
        let key: String
        let title: String
        let def: Double
        let min: Double
        let max: Double
        let step: Double
        let isInt: Bool
        var unit: String = ""
        var note: String? = nil
        var intNames: [String] = []
        var id: String { key }
    }

    struct Group {
        let title: String
        let knobs: [Knob]
        var footer: String? = nil
    }

    /// 默认值必须与 Runner 侧 `UnlockTuning.swift` 一致，否则「恢复默认」会把值写成另一套。
    static let groups: [Group] = [
        Group(title: "上滑手势", knobs: [
            Knob(key: "unlock_swipe_from_x", title: "起点 X", def: 0.50, min: 0, max: 1, step: 0.01, isInt: false),
            Knob(key: "unlock_swipe_from_y", title: "起点 Y", def: 0.88, min: 0, max: 1, step: 0.01, isInt: false),
            Knob(key: "unlock_swipe_to_x", title: "终点 X", def: 0.50, min: 0, max: 1, step: 0.01, isInt: false),
            Knob(key: "unlock_swipe_to_y", title: "终点 Y", def: 0.15, min: 0, max: 1, step: 0.01, isInt: false),
            Knob(key: "unlock_swipe_hold_s", title: "起手按住", def: 0.12, min: 0, max: 1.5, step: 0.01, isInt: false, unit: "秒"),
            Knob(key: "unlock_swipe_hold_end_s", title: "到位后停留", def: 0.15, min: 0, max: 1.5, step: 0.01, isInt: false, unit: "秒"),
            Knob(key: "unlock_swipe_velocity", title: "拖拽速度", def: 0, min: 0, max: 2, step: 1, isInt: true,
                 intNames: ["慢", "默认", "快"]),
            Knob(key: "unlock_swipe_retry_lift", title: "重试再上抬", def: 0.10, min: 0, max: 0.30, step: 0.01, isInt: false),
            Knob(key: "unlock_swipe_gap_s", title: "滑后等待", def: 0.50, min: 0.05, max: 3, step: 0.01, isInt: false, unit: "秒"),
            Knob(key: "unlock_swipe_max", title: "最多滑", def: 3, min: 0, max: 5, step: 1, isInt: true, unit: "次"),
        ], footer: "起点/终点是屏幕归一化坐标：0 在左上，1 在右下。1.0.47 的 0.92→0.35 在真机上滑不到位就回弹，现在默认 0.88→0.15、慢速、松手前停一下。"),
        Group(title: "唤醒与预算", knobs: [
            Knob(key: "unlock_wake_settle_s", title: "点亮后等待", def: 0.35, min: 0, max: 2, step: 0.01, isInt: false, unit: "秒"),
            Knob(key: "unlock_wake_luma", title: "判黑阈值", def: 0.06, min: 0, max: 0.5, step: 0.01, isInt: false,
                 note: "平均亮度低于这个值才按电源键，避免把亮着的屏幕按熄。"),
            Knob(key: "unlock_snapshot_gate_s", title: "找键盘时间闸", def: 4.0, min: 1, max: 15, step: 0.1, isInt: false, unit: "秒"),
            Knob(key: "unlock_type_deadline_s", title: "按键截止", def: 4.6, min: 1, max: 20, step: 0.1, isInt: false, unit: "秒",
                 note: "找键盘花到这么久还没开始按，就不按了——按下去只会落在调用方放弃之后。"),
        ]),
        Group(title: "盲点键盘", knobs: [
            Knob(key: "unlock_keypad_blind", title: "盲点模式", def: 1, min: 0, max: 1, step: 1, isInt: true,
                 note: "密码键盘不在可读元素树里，读不到数字。打开后不再找元素，直接按下面四个数摆出的网格点。",
                 intNames: ["关", "开"]),
            Knob(key: "unlock_dry_run", title: "干跑（只验页面不输入）", def: 0, min: 0, max: 1, step: 1, isInt: true,
                 note: "1 = 只确认上滑后真到了密码页并算出按键坐标，不输入、不计失败",
                 intNames: ["关", "开"]),
            Knob(key: "unlock_keypad_left_x", title: "第 1 列圆心 X", def: 99.0, min: 0, max: 400, step: 0.5, isInt: false, unit: "pt"),
            Knob(key: "unlock_keypad_col_gap", title: "列间距", def: 101.7, min: 0, max: 300, step: 0.1, isInt: false, unit: "pt"),
            Knob(key: "unlock_keypad_top_y", title: "第 1 行圆心 Y", def: 341.0, min: 0, max: 1200, step: 0.5, isInt: false, unit: "pt"),
            Knob(key: "unlock_keypad_row_gap", title: "行间距", def: 95.7, min: 0, max: 300, step: 0.1, isInt: false, unit: "pt"),
        ], footer: "单位是屏幕点（pt，左上原点）。402×874 机型实测：99 / 101.7 / 341 / 95.7，按键圆直径约 77pt。换机型只调这四个数。"),
        Group(title: "按键与等待", knobs: [
            Knob(key: "unlock_tap_gap_s", title: "逐位间隔", def: 0.08, min: 0.02, max: 0.60, step: 0.01, isInt: false, unit: "秒"),
            Knob(key: "unlock_tap_same_gap_s", title: "同位间隔", def: 0.45, min: 0.05, max: 1.50, step: 0.05, isInt: false, unit: "秒",
                 note: "连续两位号码相同时额外拉开的间隔，防被当成双击"),
            Knob(key: "unlock_tap_verify_s", title: "连点后校验", def: 1.2, min: 0.2, max: 6, step: 0.1, isInt: false, unit: "秒"),
            Knob(key: "unlock_tap_probe", title: "逐位回读圆点", def: 1, min: 0, max: 1, step: 1, isInt: true,
                 note: "1 = 每点一位回读圆点数写进日志，定位丢在哪一位",
                 intNames: ["关", "开"]),
            Knob(key: "unlock_wait_s", title: "等解锁结果", def: 2.5, min: 0.3, max: 10, step: 0.1, isInt: false, unit: "秒"),
        ]),
    ]

    static var allKnobs: [Knob] {
        groups.flatMap { $0.knobs }
    }
}