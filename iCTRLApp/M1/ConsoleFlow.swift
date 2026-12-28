import Foundation

/// The end-to-end run M1 was scoped around, as one button:
/// dim → read the screen → locate → tap → keep awake → restore.
///
/// Two rules shape the code below.
///
/// 1. Restore always runs. A failed middle phase that leaves the phone dimmed
///    with keep-awake on is worse than the failure itself — the user has to
///    find the phone and fix it by hand.
/// 2. Every phase is recorded, including the ones that could not start. A
///    console that only shows the phase it reached tells you nothing about why
///    the run stopped where it did.
@MainActor
final class ConsoleFlow: ObservableObject {

    enum Phase: String, CaseIterable {
        case dim = "压暗"
        case read = "读屏"
        case locate = "定位"
        case tap = "点击"
        case keepAwake = "常亮"
        case restore = "恢复"
    }

    struct Step: Identifiable {
        let id = UUID()
        var phase: Phase
        var ok: Bool
        var backend: ZD.Backend
        var ms: Int
        var detail: String
    }

    @Published private(set) var steps: [Step] = []
    @Published private(set) var running = false
    @Published private(set) var lastError: String?

    /// Where the dim step aims. 0.05 is below this panel's floor, so the
    /// read-back saturates to 0 — the intended "as dark as it goes", and the
    /// reason A1's verdict is judged against the previous value, not this one.
    @Published var dimLevel: Double = 0.05
    /// Element to look for in the dumped tree. Defaults to the Settings icon,
    /// present on the home screen this flow starts from.
    @Published var targetLabel: String = "设置"

    func reset() {
        steps = []
        lastError = nil
    }

    func run(client: RunnerClient, caps: DeviceCapabilities) async {
        guard !running else { return }
        running = true
        reset()
        defer { running = false }

        // 1 — dim (host)
        var clock = CFAbsoluteTimeGetCurrent()
        func lap() -> Int {
            let now = CFAbsoluteTimeGetCurrent()
            let ms = Int((now - clock) * 1000)
            clock = now
            return ms
        }
        record(.dim, caps.setBrightness(dimLevel), elapsed: lap())

        // 2 — read the screen (runner)
        var snapshot: [String: Any] = [:]
        clock = CFAbsoluteTimeGetCurrent()
        do {
            snapshot = try await client.call(
                ZD.Method.pageSource,
                [ZD.Param.maxDepth: 24, ZD.Param.maxElements: 400],
                timeout: 20
            )
            let nodes = ZDTree.countNodes(in: snapshot)
            record(.read, .pass("读到 \(nodes) 个节点。", backend: .runner, detail: ["nodes": nodes]), elapsed: lap())
        } catch {
            record(.read, .fail(ZD.describe(error), backend: .runner), elapsed: lap())
        }

        // 3 — locate (pure local work on the reply)
        clock = CFAbsoluteTimeGetCurrent()
        var hit: ZDTree.Hit?
        if snapshot.isEmpty {
            record(.locate, .fail("没有读屏结果，无法定位。", backend: .runner), elapsed: lap())
        } else if let found = ZDTree.firstNode(label: targetLabel, in: snapshot) {
            hit = found
            record(.locate,
                   .pass("命中「\(found.label)」中心 (\(Int(found.x)), \(Int(found.y)))。",
                       backend: .runner,
                       detail: ["x": found.x, "y": found.y, "label": found.label]),
                   elapsed: lap())
        } else {
            record(.locate, .fail("读屏结果里没有标签含「\(targetLabel)」的可点击元素。", backend: .runner), elapsed: lap())
        }

        // 4 — tap (runner)
        clock = CFAbsoluteTimeGetCurrent()
        if let target = hit {
            do {
                let reply = try await client.call(
                    ZD.Method.tap,
                    [ZD.Param.x: target.x, ZD.Param.y: target.y],
                    timeout: 20
                )
                var text = "已点击 (\(Int(target.x)), \(Int(target.y)))"
                if let settle = reply["settle"] as? [String: Any], let stable = settle["stable"] as? Bool {
                    text += stable ? "，页面已稳定。" : "，页面仍在变化。"
                } else {
                    text += "。"
                }
                record(.tap, .pass(text, backend: .runner), elapsed: lap())
            } catch {
                record(.tap, .fail(ZD.describe(error), backend: .runner), elapsed: lap())
            }
        } else {
            record(.tap, .fail("跳过：第 3 步没有可点击目标。", backend: .runner), elapsed: lap())
        }

        // 5 — keep awake (host; the runner cannot, see A3)
        clock = CFAbsoluteTimeGetCurrent()
        record(.keepAwake, caps.setKeepAwake(true), elapsed: lap())

        // 6 — restore, unconditionally
        clock = CFAbsoluteTimeGetCurrent()
        let brightnessBack = caps.restoreBrightness()
        let awakeBack = caps.setKeepAwake(false)
        let restoreOK = brightnessBack.ok && awakeBack.ok
        record(.restore,
               restoreOK
                   ? .pass("亮度已恢复，常亮已关。", backend: .host, detail: brightnessBack.detail)
                   : .fail("恢复不完整：\(brightnessBack.summary) / \(awakeBack.summary)", backend: .host),
               elapsed: lap())
    }

    private func record(_ phase: Phase, _ outcome: ZD.Outcome, elapsed: Int) {
        steps.append(Step(phase: phase, ok: outcome.ok, backend: outcome.backend, ms: elapsed, detail: outcome.summary))
        if !outcome.ok {
            lastError = "\(phase.rawValue)：\(outcome.summary)"
        }
    }

    var summary: String {
        guard !steps.isEmpty else { return "未运行" }
        let passed = steps.filter { $0.ok }.count
        return "\(passed)/\(steps.count) 步通过"
    }
}
