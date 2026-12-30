import Foundation
import UIKit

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
        case home = "回主屏"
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

    /// Set by the background-task expiration handler. The system taking the time
    /// back is the one fact that explains a run stalling halfway with no error at
    /// all: the process was frozen, not waiting on anything.
    private var bgExpired = false

    /// Where the dim step aims. 0.05 is below this panel's floor, so the
    /// read-back saturates to 0 — the intended "as dark as it goes", and the
    /// reason A1's verdict is judged against the previous value, not this one.
    @Published var dimLevel: Double = 0.05
    /// Element to look for in the dumped tree — a home screen icon name ("设置"
    /// is what iOS labels the Settings icon, not the app's own title). The run
    /// presses home first, so the tree it searches is the home screen.
    ///
    /// Empty means "pick something": the home screen this flow lands on may have
    /// no 设置 icon at all (App Library page, a folder left open), and a run that
    /// fails because of which page the phone happened to be on tells you nothing
    /// about the channel.
    @Published var targetLabel: String = ""

    /// Icon names worth preferring when picking automatically, in order.
    private static let preferredLabels = ["设置", "相机", "照片", "时钟", "日历",
                                         "地图", "天气", "备忘录", "提醒事项", "计算器"]
    /// Never tap these on the way through: the run is meant to open something,
    /// not to uninstall it.
    private static let bannedWords = ["删除", "卸载", "抹掉", "重设", "登出",
                                      "退出", "购买", "取消", "关闭", "停用"]

    /// Everything above this y is the status bar (clock, signal, battery). It is
    /// full of labelled elements that look exactly like tappable ones, and the
    /// first run auto-picked the clock at (81, 33). Home screen icons start well
    /// below it.
    /// Tunable: 80pt is right for one status-bar height and a guess for the others.
    private static var statusBarBottom: Double {
        ZDParamStore.double("flow_status_bar_bottom")
    }

    /// Labels the status bar is made of. The clock arrives as "10:004" — the
    /// time with a badge digit glued on — so this matches a prefix, not an exact
    /// time.
    private static func looksLikeChrome(_ label: String) -> Bool {
        let t = label.trimmingCharacters(in: .whitespaces)
        if t.range(of: "^[0-9]{1,2}:[0-9]{2}", options: .regularExpression) != nil { return true }
        if t.range(of: "^[0-9]{1,3}%$", options: .regularExpression) != nil { return true }
        let chrome = ["电池", "电量", "Wi-Fi", "无线局域网", "蜂窝", "信号",
                      "运营商", "中国移动", "中国联通", "中国电信"]
        return chrome.contains { t.contains($0) }
    }

    func reset() {
        steps = []
        lastError = nil
    }

    func run(client: RunnerClient, caps: DeviceCapabilities) async {
        guard !running else { return }
        running = true
        reset()

        // iOS freezes a backgrounded app within seconds. This flow's whole point
        // is to send this console to the background — that is what 回主屏 means —
        // and then keep talking to the runner, so 1.0.17 measured 48s, 84s and
        // 143s for a read the runner itself finished in 349ms. Three different
        // durations for the same call rules out any timeout: the process was
        // suspended with the call still pending, and each number tracks how long
        // until someone happened to bring the console back. Skipping 回主屏
        // measured 895ms and the delay vanished, which is what settles it.
        //
        // beginBackgroundTask buys time to keep executing, and it has to be asked
        // for from the foreground: once suspended, no code here runs to make the
        // request. So it goes above step 1, and everything — including 恢复, which
        // must run on every path — happens inside it.
        bgExpired = false
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        if ZDParamStore.bool("flow_bg_task") {
            bgTask = UIApplication.shared.beginBackgroundTask(withName: "zhangduo.flow") { [weak self] in
                // The system took the time back. Record it and hand the task in,
                // or the app is killed instead of merely suspended.
                self?.bgExpired = true
            }
        }
        let bgRequested = bgTask != .invalid

        defer {
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
            running = false
        }

        // Every step below can be skipped on its own, so the values they hand
        // to each other are declared here: what step 2 produces, step 3 reads,
        // and that cannot live inside step 2's branch.
        let cfg = ZD.ReadConfig.load()
        var snapshot: [String: Any] = [:]
        var hit: ZDTree.Hit?
        // Whether the home screen was actually reached, and who was in front when
        // the tree was fetched. Both are reported by the runner now; without them
        // a run can say 回主屏 pass and 读屏 pass while describing a different app.
        var homeOk = true
        var frontAtRead = "?"
        var springboardFront = true

        var clock = CFAbsoluteTimeGetCurrent()
        func lap() -> Int {
            let now = CFAbsoluteTimeGetCurrent()
            let ms = Int((now - clock) * 1000)
            clock = now
            return ms
        }

        if ZDParamStore.bool("flow_skip_home") {
            record(.home, .pass("已跳过（调试参数）。"), elapsed: 0)
        } else {
            // 1 — home first (runner). page_source reads whatever app is in front,
            // and when this button is pressed that is this console: the tree came
            // back as this very list, four nodes, no 设置 anywhere in it. Going home
            // is also what makes the target label mean anything -- it is a home
            // screen icon name, not the Settings app's own title.
            clock = CFAbsoluteTimeGetCurrent()
            do {
                let reply = try await client.call(ZD.Method.home, timeout: 10)
                // The runner verifies the switch itself and says how it landed.
                // "verified" means SpringBoard was SEEN in front; without it 回主屏
                // was a promise, and 1.0.15 kept it by reading the console anyway.
                var verified = (reply["verified"] as? NSNumber)?.boolValue ?? false
                var via = (reply["via"] as? String) ?? "?"
                var sbPid = (reply["springboard_pid"] as? NSNumber)?.intValue ?? 0
                var frontPid = (reply["frontmost_pid"] as? NSNumber)?.intValue ?? 0
                var sbState = (reply["springboard_state"] as? NSNumber)?.intValue ?? -1
                var how = via == "activate" ? "Home 键无效，改用激活 SpringBoard" : "Home 键"
                var detail: [String: Any] = ["via": via, "verified": verified,
                                             "springboard_pid": sbPid, "frontmost_pid": frontPid,
                                             "springboard_state": sbState]
                if let prev = reply["previous_app"] as? String { detail["previous_app"] = prev }
                if ZDParamStore.bool("flow_home_verify"), !verified {
                    // Ask for the switch explicitly, then ask the runner again.
                    // The runner's own fallback only fires when IT can tell the
                    // press did not land — and a stale app state is exactly what
                    // hides that, so from here the decision rides on pids.
                    var retried = false
                    if (try? await client.call(ZD.Method.activateApp,
                                               [ZD.Param.bundleId: ZD.springBoard],
                                               timeout: 10)) != nil {
                        retried = true
                        try? await Task.sleep(nanoseconds: 800 * 1_000_000)
                        if let again = try? await client.call(ZD.Method.home, timeout: 10) {
                            verified = (again["verified"] as? NSNumber)?.boolValue ?? false
                            via = (again["via"] as? String) ?? via
                            sbPid = (again["springboard_pid"] as? NSNumber)?.intValue ?? sbPid
                            frontPid = (again["frontmost_pid"] as? NSNumber)?.intValue ?? frontPid
                            sbState = (again["springboard_state"] as? NSNumber)?.intValue ?? sbState
                            how = "先激活 SpringBoard 再校验"
                            detail["retried"] = true
                            detail["springboard_pid"] = sbPid
                            detail["frontmost_pid"] = frontPid
                            detail["verified"] = verified
                        }
                    }
                    let stateText = sbState >= 0 ? "state \(sbState)" : "state 未测"
                    if verified {
                        record(.home, .pass("已回到主屏（\(how)；前台 pid \(frontPid)，SpringBoard pid \(sbPid)，\(stateText)）。",
                                            backend: .runner, detail: detail), elapsed: lap())
                    } else {
                        record(.home,
                               .fail("按了（\(how)\(retried ? "，并再激活了一次 SpringBoard" : "")），"
                                     + "但没能确认前台是 SpringBoard：SpringBoard pid=\(sbPid)，前台 pid=\(frontPid)，\(stateText)。"
                                     + "继续读屏，用读屏那一刻的前台来核对。",
                                     backend: .runner, detail: detail),
                               elapsed: lap())
                    }
                } else {
                    let stateText = sbState >= 0 ? "state \(sbState)" : "state 未测"
                    record(.home, .pass("已回到主屏（\(how)；前台 pid \(frontPid)，SpringBoard pid \(sbPid)，\(stateText)）。",
                                        backend: .runner, detail: detail), elapsed: lap())
                }
                let settleMs = ZDParamStore.int("flow_home_settle_ms")
                try? await Task.sleep(nanoseconds: UInt64(max(0, settleMs)) * 1_000_000)
            } catch {
                homeOk = false
                record(.home, .fail(ZD.describe(error), backend: .runner), elapsed: lap())
            }
        }

        if ZDParamStore.bool("flow_skip_read") {
            record(.read, .pass("已跳过（调试参数）。"), elapsed: 0)
        } else if !homeOk {
            // Reading now would describe whatever is still on screen and hand it
            // to 定位 as if it were the home screen. That is exactly the failure
            // this run is meant to make visible, so it stops instead.
            record(.read, .fail("回主屏没确认成功，先不读——否则读到的是别的 App。", backend: .runner), elapsed: 0)
        } else {
            // 2 — read the screen (runner). Dim used to sit right here, and that
            // was the whole bug: set_brightness is a host call, so it pulls this
            // console back to the front, and the read that followed described the
            // console — 86 nodes and 33 OCR lines of its own instructions, with a
            // console sentence chosen as the tappable element. Dim now runs after
            // the tap (step 5). A handful of nodes means the app we
            // were in never left the front — a folder still open, or the App Library
            // page (which has icons, just not the one asked for). One more Home and a
            // second read is cheap; asking the user to fix their home screen is not.
            // Read from UserDefaults at the start of every run: the console's
            // 「读屏调参」 section writes them, so a changed parameter applies to the
            // next press of the button instead of the next build.
            // cfg comes from the top of run().
            var readParams: [String: Any] = [
                ZD.Param.maxDepth: cfg.maxDepth,
                ZD.Param.maxElements: cfg.maxElements,
                ZD.Param.bundleId: cfg.bundleId,
                ZD.Param.minNodes: cfg.minNodes,
            ]
            if cfg.maxChildren > 0 { readParams[ZD.Param.maxChildren] = cfg.maxChildren }
            if cfg.visibleOnly { readParams[ZD.Param.visibleOnly] = true }
            if cfg.skipProbes { readParams[ZD.Param.skipProbes] = true }
            if !cfg.bounded { readParams[ZD.Param.bounded] = false }
            if cfg.probeAX { readParams[ZD.Param.probeAX] = true }
            // "auto" is the runner's own rule; send nothing and it applies.
            let ocrMode = ZDParamStore.string("read_ocr_mode")
            if ocrMode != "auto" { readParams["ocr_mode"] = ocrMode }

            clock = CFAbsoluteTimeGetCurrent()
            // The home transition is an animation; reading through it returns the
            // previous page's tree (four nodes, the app we just left). Waiting costs
            // less than a second, a re-read costs a lot more.
            try? await Task.sleep(nanoseconds: UInt64(max(0, cfg.settleMs)) * 1_000_000)
            for attempt in 1...max(1, cfg.attempts) {
                do {
                    // Ask for SpringBoard by name. After `home` that IS the front
                    // app; leaving it to the runner's foreground resolution is what
                    // produced a 4-node tree, because on iOS 27 that resolution can
                    // fail and the runner then read its own host app instead.
                    // Every value here comes from 「读屏调参」. max_children 0 is
                    // deliberately absent: the runner decides (50 for SpringBoard).
                    // 1.0.6 sent 800 and the private AX request answered with a root
                    // of four children, so a hard-coded value is not a safe default.
                    snapshot = try await client.call(
                        ZD.Method.pageSource,
                        readParams,
                        timeout: 20
                    )
                    // Not ZDTree.countNodes: that counts dictionaries in the reply,
                    // so adding a diagnostic object bumped it from 4 to 5 and looked
                    // like the tree had grown. These are the numbers that mean
                    // something.
                    let axCount = (snapshot["total_returned"] as? NSNumber)?.intValue ?? 0
                    let ocrCount = (snapshot["ocr_count"] as? NSNumber)?.intValue ?? 0
                    let nodes = axCount + ocrCount
                    if nodes >= 8 || attempt == max(1, cfg.attempts) {
                        let suffix = attempt > 1 ? "（第二次回主屏后又读了一次）" : ""
                        // What was actually read, and where the time went: a sparse
                        // tree means two very different things depending on whether
                        // the fetch was bounded or fell back to a full snapshot.
                        var detail: [String: Any] = ["nodes": nodes, "attempt": attempt,
                                                     "knobs": ZDParamStore.changedSummary(),
                                                     "ax_nodes": axCount, "ocr_nodes": ocrCount]
                        if let from = snapshot["bundle_id_resolved"] as? String { detail["read"] = from }
                        // Who was in front while it was fetched. "the tree came from
                        // SpringBoard" and "the phone was showing the home screen"
                        // are different facts, and only the second one makes the
                        // coordinates in this reply mean anything.
                        if let front = snapshot["front_bundle_id"] as? String {
                            frontAtRead = front
                            detail["front"] = front
                        }
                        if let sf = snapshot["springboard_front"] as? NSNumber {
                            springboardFront = sf.boolValue
                            detail["springboard_front"] = springboardFront
                        }
                        if let path = snapshot["snapshot_path"] as? String { detail["path"] = path }
                        if let timing = snapshot["timing"] as? [String: Any] {
                            // NSNumber, not Int: these come out of a decoded JSON dict.
                            if let fetch = timing["fetch_ms"] as? NSNumber { detail["fetch_ms"] = fetch.intValue }
                            if let render = timing["render_ms"] as? NSNumber { detail["render_ms"] = render.intValue }
                        }
                        if cfg.dumpSource, let tree = snapshot["source"] as? String, !tree.isEmpty {
                            // What the tree actually looked like. A four-node reply
                            // is only diagnosable if you can see the four nodes —
                            // 600 chars cut the interesting half off last time.
                            detail["tree_head"] = String(tree.prefix(3000))
                                .replacingOccurrences(of: "\n", with: " │ ")
                        }
                        let path = (detail["path"] as? String) ?? "?"
                        var cost = (detail["fetch_ms"] as? Int).map { "取树 \($0)ms" } ?? ""
                        if let render = detail["render_ms"] as? Int {
                            cost += cost.isEmpty ? "渲染 \(render)ms" : "，渲染 \(render)ms"
                        }
                        let fetch = cost.isEmpty ? "" : "，\(cost)"
                        let split = ocrCount > 0 ? "无障碍 \(axCount) + OCR \(ocrCount)" : "\(axCount)"
                        let frontNote = springboardFront ? "" : "；前台不是主屏（\(frontAtRead)）"
                        record(.read, .pass("读到 \(split) 个节点\(suffix)（\(path)\(fetch)）\(frontNote)。",
                                            backend: .runner,
                                            detail: detail),
                               elapsed: lap())
                        // How much background time this run is actually running on.
                        // This is the one place where the answer is observable: the
                        // read is the step that crosses the suspension boundary, so
                        // if the grant worked, this prints a real budget instead of
                        // "unrestricted". LiveContainer loads the guest inside the
                        // host process, so whether this grant exists at all is a
                        // question only a run can answer.
                        record(.read, .pass(backgroundNote(requested: bgRequested, expired: bgExpired),
                                            backend: .host, detail: [:]), elapsed: 0)
                        // The probe is the whole point of a diagnostic run, and
                        // Step.detail is a String the view actually renders — a
                        // dictionary in `detail` would have been invisible.
                        if let probe = snapshot["ax_probe"] as? [String: Any] {
                            var bits: [String] = []
                            if let v = probe["exists"] as? NSNumber { bits.append("存在=\(v.boolValue ? 1 : 0)") }
                            if let v = probe["state"] as? NSNumber { bits.append("state=\(v.intValue)") }
                            if let v = probe["windows"] as? NSNumber { bits.append("窗口=\(v.intValue)") }
                            if let v = probe["icons"] as? NSNumber { bits.append("图标=\(v.intValue)") }
                            if let v = probe["snap_nodes"] as? NSNumber { bits.append("快照节点=\(v.intValue)") }
                            if let v = probe["probe_ms"] as? NSNumber { bits.append("自检\(v.intValue)ms") }
                            var text = "读屏自检：" + (bits.isEmpty ? "无数据" : bits.joined(separator: "，"))
                            if let names = probe["icon_labels"] as? [Any], !names.isEmpty {
                                let joined = names.compactMap { $0 as? String }.prefix(10).joined(separator: "、")
                                text += "；图标名：\(joined)"
                            }
                            if let frames = probe["window_frames"] as? [Any], !frames.isEmpty {
                                let joined = frames.compactMap { $0 as? String }.joined(separator: " ｜ ")
                                text += "；窗口框：\(joined)"
                            }
                            record(.read, .pass(text, backend: .runner, detail: ["probe": probe]), elapsed: 0)
                            if let names = probe["labels"] as? [Any], !names.isEmpty {
                                let joined = names.compactMap { $0 as? String }.prefix(18).joined(separator: "、")
                                record(.read, .pass("取到的可点名称：\(joined)", backend: .runner, detail: [:]), elapsed: 0)
                            }
                        }
                        // The tree itself. Outcome.detail is a dictionary the view
                        // never renders — Step.detail is the String it does, which
                        // is why 「结果附读屏原文」 has been silent for three builds.
                        if cfg.dumpSource, let tree = snapshot["source"] as? String, !tree.isEmpty {
                            let keep = min(tree.count, 2500)
                            let head = String(tree.prefix(keep))
                                .replacingOccurrences(of: "\n", with: " │ ")
                            record(.read, .pass("读屏原文（前\(keep)字）：\(head)",
                                                backend: .runner, detail: [:]), elapsed: 0)
                        }
                        break
                    }
                    // Wait for the page instead of pressing Home again: Home
                    // restarts the very animation we just waited out, and a read
                    // through it returns the previous page's four nodes.
                    try? await Task.sleep(nanoseconds: UInt64(max(0, cfg.retryMs)) * 1_000_000)
                } catch {
                    record(.read, .fail(ZD.describe(error), backend: .runner), elapsed: lap())
                    break
                }
            }
        }

        if ZDParamStore.bool("flow_skip_locate") {
            record(.locate, .pass("已跳过（调试参数）。"), elapsed: 0)
        } else {
            // 3 — locate (pure local work on the reply)
            clock = CFAbsoluteTimeGetCurrent()
            let wanted = targetLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if snapshot.isEmpty {
                record(.locate, .fail("没有读屏结果，无法定位。", backend: .runner), elapsed: lap())
            } else if !springboardFront {
                // The tree said SpringBoard, the pixels said something else. Every
                // coordinate in this reply belongs to the wrong screen, so picking
                // one would tap a place that only looks meaningful. Measured: this
                // is how 定位 came to choose 「掌舵控制台」 at (201,85).
                record(.locate, .fail("读屏目标虽是 SpringBoard，但读的那一刻前台是「\(frontAtRead)」，不是主屏——"
                                      + "坐标不属于主屏，不拿来点。先看「回主屏」那一步。",
                                      backend: .runner, detail: ["front": frontAtRead]),
                       elapsed: lap())
            } else if !wanted.isEmpty, let found = ZDTree.firstNode(label: wanted, in: snapshot) {
                hit = found
                record(.locate,
                       .pass("命中「\(found.label)」中心 (\(Int(found.x)), \(Int(found.y)))。",
                           backend: .runner,
                           detail: ["x": found.x, "y": found.y, "label": found.label]),
                       elapsed: lap())
            } else if wanted.isEmpty {
                // No target given: take a real element off this screen rather than
                // fail over which page the phone was on.
                // A home screen read should only ever offer app names. If the flow
                // ever runs while this console is in front again, sentences like
                // "未指定目标，自动选中…" must not become the tap target: app names are
                // short and carry no sentence punctuation.
                let homeRead = (snapshot["bundle_id_resolved"] as? String) == ZD.springBoard
                    && ZDParamStore.bool("read_guard_home")
                // Which half of the reply to pick from. On the home screen the AX
                // tree is an empty shell (Application / Window / Other, no labels)
                // while the pixels carry the icon names — so "ocr" is the clean
                // pool there, and mixing the two is what let a console title sit in
                // the same pool as app names.
                let poolMode = ZDParamStore.string("read_pool").lowercased()
                let everyHit = ZDTree.candidateHits(in: snapshot, limit: 60)
                func isOCR(_ c: ZDTree.Hit) -> Bool { c.type.lowercased().contains("ocr") }
                let poolSource: [ZDTree.Hit]
                switch poolMode {
                case "ocr": poolSource = everyHit.filter { isOCR($0) }
                case "ax": poolSource = everyHit.filter { !isOCR($0) }
                default: poolSource = everyHit
                }
                let pool = poolSource.filter { candidate in
                    candidate.y > Self.statusBarBottom
                        && !Self.looksLikeChrome(candidate.label)
                        && !Self.bannedWords.contains { candidate.label.contains($0) }
                        && (!homeRead || (candidate.label.count <= ZDParamStore.int("read_guard_max_len")
                            && !candidate.label.contains("，")
                            && !candidate.label.contains("。")))
                }
                // An icon is what a home screen is made of; the type is the runner's
                // own classification, so this is not a guess about labels.
                let picked = pool.first { candidate in
                    Self.preferredLabels.contains { candidate.label.contains($0) }
                } ?? pool.first { $0.type.lowercased().contains("icon") }
                    ?? pool.first { $0.type.lowercased().contains("button") }
                    ?? pool.first
                if let found = picked {
                    hit = found
                    record(.locate,
                           .pass("未指定目标，自动选中「\(found.label)」中心 (\(Int(found.x)), \(Int(found.y)))。",
                               backend: .runner,
                               detail: ["x": found.x, "y": found.y, "label": found.label, "auto": true]),
                           elapsed: lap())
                } else {
                    var why = "目标留空，这次读屏里也没有可点的元素（\(ZDTree.countNodes(in: snapshot)) 个节点）。"
                    if poolMode == "ocr", !everyHit.isEmpty {
                        why += " 候选池设成了「只用 OCR」，但这次没拿到 OCR 文本——把它改回 auto，或把 OCR 模式设成 always。"
                    }
                    record(.locate, .fail(why, backend: .runner),
                           elapsed: lap())
                }
            } else {
                var why = "读屏结果里没有标签含「\(wanted)」的可点击元素。把目标留空可自动选一个。"
                let names = ZDTree.candidateLabels(in: snapshot, limit: 10)
                if names.isEmpty {
                    why += " 这次一个带坐标的元素都没读到，前台可能不是主屏或读屏被拒。"
                } else {
                    why += " 当时读到的元素：" + names.joined(separator: "／")
                }
                record(.locate, .fail(why, backend: .runner), elapsed: lap())
            }
        }

        if ZDParamStore.bool("flow_skip_tap") {
            record(.tap, .pass("已跳过（调试参数）。"), elapsed: 0)
        } else {
            // 4 — tap (runner)
            clock = CFAbsoluteTimeGetCurrent()
            if let target = hit {
                do {
                    // An OCR hit is text, and on the home screen that text is the
                    // app's name under its icon: tapping the text taps nothing. The
                    // icon sits above it, so the tap moves up before it lands.
                    var tapX = target.x
                    var tapY = target.y
                    var shifted = false
                    if target.type.lowercased().contains("ocr"), cfg.iconTapOffset > 0 {
                        let raised = target.y - cfg.iconTapOffset
                        if raised > Self.statusBarBottom + 4 { tapY = raised; shifted = true }
                    }
                    let reply = try await client.call(
                        ZD.Method.tap,
                        [ZD.Param.x: tapX, ZD.Param.y: tapY],
                        timeout: 20
                    )
                    var text = "已点击 (\(Int(tapX)), \(Int(tapY)))"
                    if shifted { text += "（按「图标在文字上方」上移了 \(Int(cfg.iconTapOffset))pt）" }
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
        }

        if ZDParamStore.bool("flow_skip_dim") {
            record(.dim, .pass("已跳过（调试参数）。"), elapsed: 0)
        } else {
            // 5 — dim (host). Deliberately after the tap: see step 2.
            clock = CFAbsoluteTimeGetCurrent()
            record(.dim, caps.setBrightness(dimLevel), elapsed: lap())
        }

        // Remembered so step 7 can put the switch back the way it found it.
        // A run must not silently undo a keep-awake the operator turned on:
        // that reset is what made the switch look like it never stuck.
        let keepAwakeAtStart = caps.keepAwake

        if ZDParamStore.bool("flow_skip_keepawake") {
            record(.keepAwake, .pass("已跳过（调试参数）。"), elapsed: 0)
        } else {
            // 6 — keep awake (host; the runner cannot, see A3)
            clock = CFAbsoluteTimeGetCurrent()
            record(.keepAwake, caps.setKeepAwake(true), elapsed: lap())
        }

        if ZDParamStore.bool("flow_skip_restore") {
            record(.restore, .pass("已跳过（调试参数）——亮度和常亮都没有恢复。"), elapsed: 0)
        } else {
            // 7 — restore, unconditionally
            clock = CFAbsoluteTimeGetCurrent()
            let brightnessBack = caps.restoreBrightness()
            // Only release the wake lock this run took. If it was already on
            // before the run started, leave it on.
            let awakeBack = caps.setKeepAwake(keepAwakeAtStart)
            let restoreOK = brightnessBack.ok && awakeBack.ok
            record(.restore,
                   restoreOK
                       ? .pass(keepAwakeAtStart ? "亮度已恢复，常亮按原设置保持开启。"
                                                : "亮度已恢复，常亮已关。",
                               backend: .host, detail: brightnessBack.detail)
                       : .fail("恢复不完整：\(brightnessBack.summary) / \(awakeBack.summary)", backend: .host),
                   elapsed: lap())
        }

        // If the grant ran out mid-run, say so. From that point on the app was
        // frozen between steps, so the durations above measure time nobody was
        // executing rather than the runner being slow. Recorded as a note, not a
        // failure: the run itself may still have done everything it was asked to.
        if bgRequested && bgExpired {
            record(.restore,
                   .pass("后台额度中途用尽——从某一步起掌舵被冻结，各步耗时会偏大，不代表 Runner 慢。",
                         backend: .host, detail: [:]),
                   elapsed: 0)
        }

    }

    /// What the system says is left of this run's background time. While the app
    /// is in the foreground it reports a practically infinite value, so anything
    /// under a minute means the flow really is executing while backgrounded. That
    /// number decides whether one press can finish the whole sequence, or whether
    /// the orchestration has to move into the runner instead: a frozen app cannot
    /// read a reply no matter how the steps are ordered.
    private func backgroundNote(requested: Bool, expired: Bool) -> String {
        guard requested else { return "后台额度：未申请（「后台任务保活」关着）——回主屏后掌舵会被冻结" }
        if expired { return "后台额度：已被系统收回——剩下的步骤会被冻结" }
        let remain = UIApplication.shared.backgroundTimeRemaining
        if remain > 600 { return "后台额度：未受限（此刻按前台额度计）" }
        let warnAt = Double(ZDParamStore.int("flow_bg_warn_ms")) / 1000
        let flag = remain < warnAt ? "，低于告警线 \(Int(warnAt))s" : ""
        return "后台额度：剩余 " + String(format: "%.1fs", remain) + flag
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
