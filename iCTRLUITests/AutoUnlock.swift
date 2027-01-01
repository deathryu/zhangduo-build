import Foundation
import UIKit
import Security
import XCTest

// MARK: - 锁屏密码保管

/// 锁屏密码的唯一存放点。
///
/// 红线（任何后续改动都不能破）：
/// 1. 密码不进日志、不进 config、不进 page_source / elements、不进错误消息。
/// 2. Keychain 一份 + 内存一份，只在本 Runner 进程内使用，不落盘明文、不外传。
/// 3. 连续失败 2 次即停手，只有重设密码才清零——多试几次的风险是被系统
///    判安全锁定，甚至按设备设置抹掉数据，这个代价远大于「自动解锁失败」。
///
/// 可访问性必须是 AfterFirstUnlockThisDeviceOnly：解锁动作发生时屏幕是锁着的，
/// WhenUnlocked 在锁屏状态下读不到，等于这个功能永远失败。代价是锁屏时也能读，
/// 所以只存本机、不参与 iCloud 备份。
final class UnlockVault {

    static let shared = UnlockVault()

    /// 连续失败到这个次数就停手。
    static let maxFailures = 2
    /// 只接受数字：锁屏键盘是数字键盘，带字母的密码存得住却打不回去。
    static let minLength = 4
    static let maxLength = 12

    private let service = "com.deathryu.zhangduo.auth"
    private let account = "unlock.password"

    private var memoryCopy: String?
    private(set) var failures = 0
    /// "keychain" / "memory" / "none"
    private(set) var backend = "none"
    /// 最近一次 Keychain 原始状态码，排障用（不含密码）。
    private(set) var lastKeychainStatus: Int32 = 0

    private init() {}

    enum StoreResult {
        case ok(backend: String)
        case rejected(String)
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// 存一次。校验不过就拒，不做截断、不做猜测。
    func store(_ password: String) -> StoreResult {
        let trimmed = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= Self.minLength, trimmed.count <= Self.maxLength else {
            return .rejected("password must be \(Self.minLength) to \(Self.maxLength) characters")
        }
        guard trimmed.allSatisfy({ $0.isNumber }) else {
            return .rejected("only digits are supported — the lock-screen keypad is numeric, so a password with letters would be stored but could never be typed back")
        }
        memoryCopy = trimmed
        failures = 0
        SecItemDelete(baseQuery() as CFDictionary)
        var q = baseQuery()
        q[kSecValueData as String] = Data(trimmed.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        lastKeychainStatus = status
        if status == errSecSuccess {
            backend = "keychain"
            return .ok(backend: "keychain")
        }
        // 典型失败 -34018 errSecMissingEntitlement：Runner 的 entitlements 里没有
        // keychain-access-groups。这时退回内存——本进程内可用，Runner 重启后失效。
        // 如实回报 backend，不假装存上了。
        backend = "memory"
        return .ok(backend: "memory")
    }

    /// Keychain 里是否存在条目（不问内容）。只有它会区分
    /// 「没存过密码」和「存了但重启后还没首次解锁、Keychain 仍封着」。
    func hasStoredItem() -> Bool {
        var q = baseQuery()
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    /// 读回密码。内存优先——进程内已经用过就不必再问 Keychain。
    func password() -> String? {
        if let m = memoryCopy { return m }
        var q = baseQuery()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        lastKeychainStatus = status
        guard status == errSecSuccess,
              let data = item as? Data,
              let s = String(data: data, encoding: .utf8) else { return nil }
        memoryCopy = s
        backend = "keychain"
        return s
    }

    var hasPassword: Bool { password() != nil }

    @discardableResult
    func clear() -> Bool {
        let had = password() != nil
        memoryCopy = nil
        SecItemDelete(baseQuery() as CFDictionary)
        backend = "none"
        failures = 0
        return had
    }

    var lockedOut: Bool { failures >= Self.maxFailures }

    var remainingAttempts: Int { max(0, Self.maxFailures - failures) }

    @discardableResult
    func noteFailure() -> Int {
        failures += 1
        return failures
    }

    func resetFailures() {
        failures = 0
    }

    func status(locked: Bool) -> [String: JSONValue] {
        [
            "has_password": .bool(hasPassword),
            "backend": .string(backend),
            "is_locked": .bool(locked),
            "failures": .int(failures),
            "remaining_attempts": .int(remainingAttempts),
            "locked_out": .bool(lockedOut),
            "keychain_status": .int(Int(lastKeychainStatus)),
            "supports": .string("numeric passcode, \(Self.minLength)-\(Self.maxLength) digits, lock-screen keypad only"),
            "never_supported": .array([
                .string("Face ID / Touch ID — this types the passcode, it does not stand in for biometrics"),
                .string("alphanumeric passcodes — the numbers-only keypad is what gets tapped"),
                .string("the first unlock after a reboot — iOS keeps the keychain sealed until one manual unlock"),
            ]),
            "note": .string("The password itself is never returned, logged or written to config; it only ever leaves this process as key taps. The failure count resets on a successful unlock or on set_unlock_password."),
        ]
    }
}

// MARK: - 自动解锁 RPC

extension ActionHandler {

    /// set_unlock_password —— 存一次密码。密码只进 Keychain 与内存，不回显。
    func setUnlockPassword(_ cmd: ActionCommand) -> ([String: JSONValue]?, JSONRPCError?) {
        let raw = cmd.rawParams?["password"]?.stringValue ?? cmd.text ?? ""
        guard !raw.isEmpty else {
            return (nil, JSONRPCError(code: -32602, message:
                "set_unlock_password needs password: the lock-screen passcode, digits only.", data: nil))
        }
        switch UnlockVault.shared.store(raw) {
        case .rejected(let why):
            return (nil, JSONRPCError(code: -32602, message: "set_unlock_password: \(why).", data: nil))
        case .ok(let backend):
            iCTRLUITests.logBuffer.append("🔐 set_unlock_password stored (\(raw.count) digits, backend=\(backend))")
            var out: [String: JSONValue] = [
                "stored": .bool(true),
                "backend": .string(backend),
                "length": .int(raw.count),
                "failures_reset": .bool(true),
                "keychain_status": .int(Int(UnlockVault.shared.lastKeychainStatus)),
            ]
            out["note"] = .string(backend == "keychain"
                ? "Kept in the runner keychain (this device only) plus memory. unlock_now can read it while the screen is locked — that is the whole point of the accessibility class it uses."
                : "The runner keychain refused the write, so it lives in memory only: unlock_now works until the runner process restarts, then set it again. unlock_status reports the same backend value.")
            return (out, nil)
        }
    }

    /// clear_unlock_password —— 删掉密码，顺带清零失败计数。
    func clearUnlockPassword() -> ([String: JSONValue]?, JSONRPCError?) {
        let had = UnlockVault.shared.clear()
        if had { iCTRLUITests.logBuffer.append("🔓 clear_unlock_password") }
        return ([
            "cleared": .bool(true),
            "had_password": .bool(had),
            "note": .string(had
                ? "Forgotten — unlock_now now answers no_password. Nothing else on the device changed."
                : "There was nothing stored, so this was a no-op."),
        ], nil)
    }

    /// unlock_status —— 只读：存没存、锁没锁、还剩几次、屏黑不黑、前台是谁。
    ///
    /// 「锁着」其实有两种，处理方式不同：屏是黑的（要先点亮）和屏亮着停在
    /// 锁屏界面（直接上滑输密码）。这里把亮度一起带出来，调用方不用再多问
    /// 一次 get_brightness 才知道自己面对的是哪一种。
    func unlockStatus() -> ([String: JSONValue]?, JSONRPCError?) {
        let monitor = LockStateMonitor.shared()
        let locked = monitor.refreshLockState()
        var out = UnlockVault.shared.status(locked: locked)
        if locked, let luma = averageLuma() {
            out["screen_luma"] = .double((luma * 100).rounded() / 100)
            out["screen_black"] = .bool(luma < UnlockTuning.wakeLuma)
        }
        out["foreground"] = .string(ForegroundApp.currentBundleID() ?? "unknown")
        return (out, nil)
    }
    /// unlock_now —— 唤醒 → 上滑 → 输密码 → 确认锁屏解除。
    ///
    /// 每一步都可能失败，所以返回体一定带 attempted / succeeded / reason，
    /// 不做「看起来成功」的乐观返回。trail 里只有动作名与计数，没有密码、
    /// 也没有输入的数字序列。
    func unlockNow(_ cmd: ActionCommand) -> ([String: JSONValue]?, JSONRPCError?) {
        let vault = UnlockVault.shared
        let monitor = LockStateMonitor.shared()
        let startedAt = Date()
        var trail: [String] = []

        func elapsedMs() -> Int { Int(Date().timeIntervalSince(startedAt) * 1000) }

        func reply(_ attempted: Bool, _ succeeded: Bool, _ reason: String, _ detail: String,
                   extra: [String: JSONValue] = [:]) -> [String: JSONValue] {
            // 解锁刚成功时通知回调还没到，缓存值可能仍是 locked；这里要的是确切值。
            var out = vault.status(locked: monitor.refreshLockState())
            out["attempted"] = .bool(attempted)
            out["succeeded"] = .bool(succeeded)
            out["reason"] = .string(reason)
            out["detail"] = .string(detail)
            out["elapsed_ms"] = .int(elapsedMs())
            out["trail"] = .array(trail.map { .string($0) })
            for (k, v) in extra { out[k] = v }
            return out
        }

        if vault.lockedOut {
            return (reply(false, false, "locked_out",
                "Stopped after \(UnlockVault.maxFailures) consecutive wrong passwords, on purpose: more guessing risks a security lockout, or erasing the device on a device set that way. Call set_unlock_password again to re-arm.",
                extra: ["recovery": .string("set_unlock_password")]), nil)
        }

        guard let password = vault.password() else {
            let sealed = vault.hasStoredItem()
            return (reply(false, false, sealed ? "keychain_locked_until_first_unlock" : "no_password",
                sealed
                    ? "A password is stored, but the keychain is still sealed: after a reboot iOS releases keychain items only after one manual unlock. Unlock the device by hand once, then this works again."
                    : "No password stored yet — call set_unlock_password first.",
                extra: ["recovery": .string(sealed ? "unlock the device once by hand" : "set_unlock_password")]), nil)
        }

        if !monitor.isLocked {
            return (reply(false, true, "already_unlocked",
                "The screen was not locked, so nothing was typed."), nil)
        }

        iCTRLUITests.logBuffer.append("🔓 unlock stage: wake")
        // 1) 点亮屏幕。电源键是toggle——已经亮着再按会熄屏，所以先量亮度。
        if let luma = averageLuma(), luma < UnlockTuning.wakeLuma {
            monitor.wakeScreen()
            trail.append("woke-screen")
            Thread.sleep(forTimeInterval: UnlockTuning.wakeSettle)
        }

        // 2) 上滑到密码键盘。
        //
        // 1.0.45 是两轮 `waitFor` 轮询把 7.7~8.6 秒花在查询上，人眼看着键盘弹出来又自己收回去。
        iCTRLUITests.logBuffer.append("🔓 unlock stage: keypad")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

        // 一次快照读锁屏页；没有数字键才上滑，最多滑两次。
        // 不再用 keys/buttons/descendants 这类查询：query 返回的是「绑定」，
        // 每读一个元素的 label/identifier/value 都是一次往返，SpringBoard 树又大，
        // 累计能把 6 秒预算撑到一分钟（真机实测 61 秒才收尾）。
        // snapshot 是一趟把树整个取回来，之后全在本地读，成本有上限。
        iCTRLUITests.logBuffer.append("🔓 tune \(UnlockTuning.summary())")
        var pad = keypadSnapshot(springboard)
        iCTRLUITests.logBuffer.append("🔓 snapshot \(pad.ms)ms nodes=\(pad.nodes) keys=\(pad.points.count) sig=\(String(pad.sig.prefix(70)))")
        var swipes = 0
        let blind = UnlockTuning.keypadBlind != 0
        // 盲点模式下「找不到数字元素」是常态（键盘在 secure 上下文里），不能拿它当重滑条件。
        // 改用「页面指纹有没有变」当条件，一变就停：
        //   1.0.48 的教训：读不到就再滑，把刚弹出的键盘又推回锁屏页，越滑越远直到通知中心。
        //   1.0.49 的教训：固定只滑一次就盲点，而那一次根本没滑上去，6 个点全按在锁屏页上，
        //   报 wrong_password，白耗一次失败次数（连续 2 次就锁定）。
        // 于是规则改成：滑 → 比对指纹 → 变了才算到密码页；一直没变就一个字都不输入。
        var pageChanged = false
        while swipes < UnlockTuning.swipeMax
            && Date().timeIntervalSince(startedAt) < UnlockTuning.snapshotGate
            && (blind ? !pageChanged : pad.points.isEmpty) {
            let beforeSig = pad.sig
            swipeUpOnLockScreen(springboard, attempt: swipes + 1)
            swipes += 1
            trail.append("swipe-up")
            Thread.sleep(forTimeInterval: UnlockTuning.swipeGap)
            if let luma = averageLuma(), luma < UnlockTuning.wakeLuma {
                monitor.wakeScreen()
                trail.append("woke-screen-again")
                Thread.sleep(forTimeInterval: UnlockTuning.wakeSettle)
            }
            pad = keypadSnapshot(springboard)
            iCTRLUITests.logBuffer.append("🔓 snapshot \(pad.ms)ms nodes=\(pad.nodes) keys=\(pad.points.count) changed=\(pad.sig != beforeSig) sig=\(String(pad.sig.prefix(70)))")
            if blind && pad.sig != beforeSig {
                pageChanged = true
                trail.append("page-changed")
            }
        }
        // 盲点的前置条件：屏幕上真的已经不是原来那一屏了。少了这一步就是 1.0.49 那个 bug。
        if blind && !pageChanged {
            return (reply(true, false, "screen_unchanged",
                "Nothing was typed on purpose: the lock screen did not change after \(swipes) swipe(s), so the passcode keypad is not on screen, and tapping where the digits would be only burns a failed attempt. Check the swipe: from_y 0.88 / to_y 0.15 / velocity 0 / hold_s 0.12 / hold_end_s 0.15 are the gentlest set. Then set unlock_dry_run = 1 and run again to confirm the keypad page shows up before anything is typed.",
                extra: ["swipes": .int(swipes),
                        "tree_nodes": .int(pad.nodes),
                        "screen_digest": .array(pad.digest),
                        "snapshot_ms": .int(pad.ms)]), nil)
        }
        // 滑过头会落到通知中心：那也是「页面变了」，但按下去只会点到通知。
        if blind && pageChanged && pad.sig.contains("通知中心") {
            return (reply(true, false, "swipe_went_to_notifications",
                "The swipe carried the lock screen into Notification Centre instead of the passcode keypad, so nothing was typed. The drag is too long or too fast: raise unlock_swipe_to_y (larger means shorter drag) and lower unlock_swipe_velocity.",
                extra: ["swipes": .int(swipes),
                        "tree_nodes": .int(pad.nodes),
                        "screen_digest": .array(pad.digest)]), nil)
        }
        if !blind && pad.points.isEmpty {
            if !monitor.refreshLockState() {
                return (reply(true, true, "unlocked",
                    "No keypad was found, but the lock state says the screen is already unlocked: Face ID or a human got there first, so there was nothing to type.",
                    extra: ["swipes": .int(swipes)]), nil)
            }
            let why = pad.nodes == 0
                ? "The snapshot came back with 0 nodes: the lock screen tree was not readable at all, so this is a visibility problem rather than a naming one, and screen_digest is empty for the same reason."
                : "The tree has \(pad.nodes) nodes but none carries a digit in label / identifier / value. Either this is not the plain numeric keypad, or the keys are named differently. screen_digest shows what was actually there."
            return (reply(true, false, "no_keypad", why,
                extra: ["swipes": .int(swipes),
                        "tree_nodes": .int(pad.nodes),
                        "screen_digest": .array(pad.digest),
                        "snapshot_ms": .int(pad.ms)]), nil)
        }

        // 3) 按键。密码只在内存里过一遍，不进 trail、不进日志。
        iCTRLUITests.logBuffer.append("🔓 unlock stage: type")
        let usedBeforeTyping = Date().timeIntervalSince(startedAt)
        if usedBeforeTyping > UnlockTuning.typeDeadline {
            if !monitor.refreshLockState() {
                return (reply(true, true, "unlocked",
                    "Typing was skipped because finding the keypad used \(Int(usedBeforeTyping * 1000))ms, but by then the screen was already unlocked, by Face ID or by hand.",
                    extra: ["elapsed_ms": .int(Int(usedBeforeTyping * 1000))]), nil)
            }
            return (reply(true, false, "running_late",
                "Finding the keypad used \(Int(usedBeforeTyping * 1000))ms of the caller's timeout, so nothing was typed on purpose: typing this late would land after the caller had already given up. The keypad is usually still on screen — call unlock_now again and this second run is faster.",
                extra: ["stage": .string("before-type"), "key_mode": .string("none"),
                        "elapsed_ms": .int(Int(usedBeforeTyping * 1000))]), nil)
        }

        // 数字键坐标。
        //
        // 盲点模式（默认开）：密码键盘挂在 secure 上下文里，SpringBoard 的快照一个
        // digit 元素都不暴露，所以不找元素，直接按量好的 3 列 × 4 行网格点。
        // 坐标全部参数化，换机型只调四个数，不用出包。
        //
        // 非盲点：沿用快照里读到的 frame（老路径，留作对照与回退）。
        var keyPoints: [CGPoint] = []
        if UnlockTuning.keypadBlind != 0 {
            let screen = springboard.frame
            guard screen.width > 0, screen.height > 0 else {
                return (reply(true, false, "no_screen_frame",
                    "The SpringBoard frame came back empty, so the blind keypad grid cannot be placed. Nothing was typed.",
                    extra: ["swipes": .int(swipes)]), nil)
            }
            iCTRLUITests.logBuffer.append("🔓 blind keypad screen=\(Int(screen.width))x\(Int(screen.height))"
                + " left=\(UnlockTuning.keypadLeftX) col=\(UnlockTuning.keypadColGap)"
                + " top=\(UnlockTuning.keypadTopY) row=\(UnlockTuning.keypadRowGap)")
            for ch in password {
                guard ch.isNumber, let digit = Int(String(ch)) else {
                    // 不回显是哪一个字符：那是密码的一部分。
                    return (reply(true, false, "unsupported_keyboard",
                        "The stored password has a non-digit character in it, and the blind keypad only knows 0-9. Nothing was typed.",
                        extra: ["digits_entered": .int(0)]), nil)
                }
                let point = blindKeyPoint(digit, in: screen)
                guard point.x >= 0, point.y >= 0, point.x <= screen.width, point.y <= screen.height else {
                    return (reply(true, false, "key_off_screen",
                        "The blind key for digit \(digit) lands at (\(Int(point.x)), \(Int(point.y))), outside the \(Int(screen.width))×\(Int(screen.height)) screen. Adjust unlock_keypad_left_x / unlock_keypad_top_y / the two gaps. Nothing was typed.",
                        extra: ["digits_entered": .int(0)]), nil)
                }
                keyPoints.append(point)
            }
        } else {
            for ch in password {
                guard let p = pad.points[String(ch)] else {
                    // 同样不回显字符。
                    return (reply(true, false, "key_missing",
                        "The keypad is missing one of the stored password's keys, so this is not a plain numeric keypad. Stopped after \(keyPoints.count) keys.",
                        extra: ["digits_entered": .int(keyPoints.count),
                                "keys_found": .int(pad.points.count)]), nil)
                }
                keyPoints.append(p)
            }
        }
        // 干跑：只滑、只算坐标，一个键都不按。用来确认「滑到位了、坐标算对了」，
        // 且不消耗任何失败次数——连续两次错就锁，这种确认不能靠真按。
        if UnlockTuning.dryRun != 0 {
            var preview: [JSONValue] = []
            for (index, point) in keyPoints.enumerated() {
                preview.append(.object([
                    "i": .int(index),
                    "x": .int(Int(point.x)),
                    "y": .int(Int(point.y)),
                ]))
            }
            return (reply(false, false, "dry_run_ready",
                "Dry run: the lock screen changed after \(swipes) swipe(s) and \(keyPoints.count) key coordinates were computed, but nothing was typed because unlock_dry_run is on. Turn it back to 0 to actually unlock.",
                extra: ["swipes": .int(swipes),
                        "tree_nodes": .int(pad.nodes),
                        "dots": .int(pad.dots),
                        "key_coords": .array(preview),
                        "page_sig": .string(String(pad.sig.prefix(200)))]), nil)
        }

        // 逐位点，不再用合成连点。
        // 真机现象：6 位密码只亮 5 个圆点，把间隔调到 0.25 秒依旧。
        // 原因是合成连点之间没有真正的时间间隔：相邻两次落在同一位置的点击会被
        // iOS 判成双击，双击只算一次输入；也可能在 SpringBoard 上直接丢事件。
        // 现在一次一点，同一位号码重复出现时把间隔再拉长，并逐位回读圆点数。
        var tapped = 0
        var keyMode = "step"
        var tapLog: [String] = []
        var lastPoint: CGPoint?
        for (index, point) in keyPoints.enumerated() {
            if let last = lastPoint {
                let same = abs(last.x - point.x) < 1.0 && abs(last.y - point.y) < 1.0
                Thread.sleep(forTimeInterval: same ? UnlockTuning.tapSameGap : UnlockTuning.tapGap)
            }
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                .withOffset(CGVector(dx: point.x, dy: point.y))
                .tap()
            tapped += 1
            lastPoint = point
            // 点完立刻回读一次：丢的是第几位、丢在哪一步，日志里直接看得到。
            var dots = -1
            if UnlockTuning.tapProbe != 0 {
                let probe = keypadSnapshot(springboard)
                dots = probe.dots
                pad = probe
            }
            let line = "i=\(index) at=(\(Int(point.x)),\(Int(point.y))) dots=\(dots)"
            tapLog.append(line)
            iCTRLUITests.logBuffer.append("🔓 tap \(line)")
        }
        trail.append("tapped")

        // 4) 等锁屏解除。iOS 在最后一位就自动提交，这里只是等结果。
        iCTRLUITests.logBuffer.append("🔓 unlock stage: wait-unlock")
        let unlocked = waitFor(UnlockTuning.unlockWait) { !monitor.refreshLockState() }
        if unlocked {
            vault.resetFailures()
            trail.append("unlocked")
            var extraOut: [String: JSONValue] = [:]
            extraOut["key_mode"] = .string(keyMode)
            var foreground = ForegroundApp.currentBundleID() ?? "unknown"
            // 解锁完停在主屏，调用方接下来要操作的那个 App 已经不在了。给一个
            // 可选的「回来吧」：显式传 restore_app 就把它拉回前台，省掉调用方
            // 再发一次 launch_app —— 那一步在锁屏刚解除时很容易抢不到前台。
            if let want = cmd.rawParams?["restore_app"]?.stringValue, !want.isEmpty {
                // bringToFront 是 ActionHandler.swift 里的 private，跨文件够不着；
                // 这里直接调它内部的首选路径（LSApplicationWorkspace，不需要主线程跳转）。
                let ok = ForegroundApp.openBundleID(want)
                trail.append("restore-app")
                extraOut["restored"] = .bool(ok)
                if ok { foreground = ForegroundApp.currentBundleID() ?? want }
            }
            extraOut["foreground"] = .string(foreground)
            // 可选的自动回锁：只有显式传了 relock_after_s（>0）才锁回去，默认不锁。
            // 使用者的用法是「手机常态锁屏、只有测 App 时才解开」，测完锁回是他要的；
            // 但这绝不能是默认行为——他可能正拿着手机在用。
            if let s = cmd.rawParams?["relock_after_s"]?.doubleValue, s > 0 {
                let delay = min(s, 3600)
                extraOut["relock_after_s"] = .int(Int(delay))
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self, weak monitor] in
                    guard let monitor = monitor else { return }
                    // pressLockButton 与其它 XCUITest 调用一样要主线程，这里显式跳过去。
                    var why: String?
                    if let owner = self {
                        why = owner.runOnMain { () -> String? in
                            do { _ = try monitor.lockScreen(withTimeout: 5.0); return nil }
                            catch { return error.localizedDescription }
                        }
                    } else {
                        why = "runner gone"
                    }
                    DispatchQueue.main.async {
                        if let why = why {
                            iCTRLUITests.logBuffer.append("🔒 relock failed: \(why)")
                        } else {
                            iCTRLUITests.logBuffer.append("🔒 relock after \(Int(delay))s")
                        }
                    }
                }
            }
            return (reply(true, true, "unlocked",
                "Unlocked; the foreground app is \(foreground).",
                extra: extraOut), nil)
        }
        // 失败时屏幕若是黑的，点亮一次：密码界面无人输入会被系统收起，
        // 屏幕跟着熄掉，下一次连「手机亮着」这个前提都不成立。
        if let luma = averageLuma(), luma < UnlockTuning.wakeLuma {
            monitor.wakeScreen()
            trail.append("woke-screen-final")
        }
        let failures = vault.noteFailure()
        iCTRLUITests.logBuffer.append("🔒 unlock_now failed (\(failures)/\(UnlockVault.maxFailures))")
        return (reply(true, false, "wrong_password",
            "Typed \(tapped) digits and the screen stayed locked. That is \(failures) of \(UnlockVault.maxFailures) allowed failures; the count resets on a successful unlock or on set_unlock_password.",
            extra: ["digits_entered": .int(tapped), "key_mode": .string(keyMode),
                    "tap_log": .array(tapLog.map { .string($0) })]), nil)
    }

    // MARK: 自动解锁的零件

    /// 屏幕平均亮度（0~1）。只用来看「是不是黑着」，不参与任何精确判定。
    /// XCUIScreen 不能在后台线程读，所以走主队列。
    private func averageLuma() -> Double? {
        let shot = runOnMain { XCUIScreen.main.screenshot() }
        guard let cg = shot.image.cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        let drawn: Bool = pixel.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(data: base, width: 1, height: 1,
                                      bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        return (0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])) / 255.0
    }

    private func runOnMain<T>(_ body: () -> T) -> T {
        if Thread.isMainThread { return body() }
        return DispatchQueue.main.sync(execute: body)
    }

    /// 锁屏界面从底部往上滑。用 SpringBoard 的归一化坐标，不依赖任何 App 的 viewport。
    private func swipeUpOnLockScreen(_ springboard: XCUIApplication, attempt: Int = 1) {
        // 数值全部来自 UnlockTuning：老马 2027-01-01 定的口径——调参不重新出包，
        // 改 UserDefaults（config.set 或主 App 的「解锁参数」页）后下一次调用即生效。
        let fromY = UnlockTuning.swipeFromY
        let lift = Swift.min(Swift.max(Double(attempt - 1), 0) * UnlockTuning.swipeRetryLift, 0.20)
        let endY = Swift.max(0.02, UnlockTuning.swipeToY - lift)
        let start = springboard.coordinate(withNormalizedOffset: CGVector(dx: UnlockTuning.swipeFromX, dy: fromY))
        let end = springboard.coordinate(withNormalizedOffset: CGVector(dx: UnlockTuning.swipeToX, dy: endY))
        // 1.0.47 是 `press(forDuration: 0.05, thenDragTo:)`：距离短、速度不受控，
        // 真机上滑到一半就被判成回弹（老马实测「上划没到位，直接掉回去」）。
        // 这里显式给速度档与末端停留，滑到位后按住一下再抬手。
        start.press(forDuration: UnlockTuning.swipeHold,
                    thenDragTo: end,
                    withVelocity: Self.gestureVelocity(UnlockTuning.swipeVelocity),
                    thenHoldForDuration: UnlockTuning.swipeHoldEnd)
    }

    /// 速度档位：0 慢、1 默认、2 快。
    /// 用 XCUIGestureVelocity 的具名档位而不是自定义数值，避免踩到 init 的可用性差异。
    private static func gestureVelocity(_ code: Int) -> XCUIGestureVelocity {
        switch code {
        case 1: return .default
        case 2: return .fast
        default: return .slow
        }
    }

    /// 数字键的盲点坐标（屏幕点，左上原点）。
    ///
    /// 3 列 × 4 行：1~9 行优先排，0 在第 4 行中间。列距与行距各取一个统一值就够——
    /// 真机量过：列 99.0 / 200.7 / 302.3（间距 101.7），行 341.0 / 436.7 / 538 / 628.0
    /// （间距 95.7，341 + 3×95.7 = 628.1，与实测 0 键对得上）。
    private func blindKeyPoint(_ digit: Int, in screen: CGRect) -> CGPoint {
        let row: Int
        let col: Int
        if digit == 0 {
            row = 3
            col = 1
        } else if digit >= 1 && digit <= 9 {
            row = (digit - 1) / 3
            col = (digit - 1) % 3
        } else {
            row = 3
            col = 1
        }
        let x = UnlockTuning.keypadLeftX + Double(col) * UnlockTuning.keypadColGap
        let y = UnlockTuning.keypadTopY + Double(row) * UnlockTuning.keypadRowGap
        return CGPoint(x: x, y: y)
    }

    /// 一次快照把锁屏页读成：数字键的屏幕坐标、节点数、屏上有字元素的摘要。
    ///
    /// 为什么不用 `springboard.keys` / `buttons` / `descendants`：query 返回的是
    /// 「元素绑定」，读每个元素的 label / identifier / value 都要各走一次往返。
    /// SpringBoard 的树又大，几百个元素几下就是几千次往返——真机上 `unlock_now`
    /// 卡在 keypad 阶段 61 秒，就是这么来的。`snapshot()` 一趟把整棵树取回来，
    /// 之后全在本地读，成本有上限，还顺手把诊断信息一起带出来。
    private func keypadSnapshot(_ springboard: XCUIApplication)
        -> (points: [String: CGPoint], nodes: Int, digest: [JSONValue], sig: String, dots: Int, ms: Int) {
        let started = Date()
        var points: [String: CGPoint] = [:]
        var digest: [JSONValue] = []
        var sigParts: [String] = []
        var dots = 0
        var nodes = 0
        let limit = 4000

        func walk(_ node: XCUIElementSnapshot) {
            guard nodes < limit else { return }
            nodes += 1
            let label = node.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let ident = node.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = ((node.value as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let digit = ActionHandler.digitFrom(label: label, identifier: ident, value: value),
               points[digit] == nil {
                points[digit] = CGPoint(x: node.frame.midX, y: node.frame.midY)
            }
            // 页面指纹：只取 label / identifier，不含坐标，用来判断「屏幕还是不是原来那一屏」。
            // 它比节点数稳：锁屏页和密码页的节点数可能只差几个，文本差别却是明显的。
            if sigParts.count < 40, !(label.isEmpty && ident.isEmpty) {
                sigParts.append(label.isEmpty ? ident : label)
            }
            // 圆点数：密码页每输入一位就多一个圆点。读得到就读，读不到就是 0，
            // 至少能区分「压根没输进去」和「输进去了但数量不对」。
            let dotChars = "●•○◉"
            dots += Swift.max(label.filter { dotChars.contains($0) }.count,
                              value.filter { dotChars.contains($0) }.count)
            if digest.count < 24, !(label.isEmpty && ident.isEmpty && value.isEmpty) {
                digest.append(.object([
                    "label": .string(String(label.prefix(40))),
                    "id": .string(String(ident.prefix(40))),
                    "y": .int(Int(node.frame.midY)),
                ]))
            }
            for child in node.children { walk(child) }
        }

        // snapshot 抛的是 NSException，try? 接不住，必须走 ObjC 包装。
        if let root = ForegroundApp.safeSnapshot(ofElement: springboard) as? XCUIElementSnapshot {
            walk(root)
        }
        return (points, nodes, digest, "\(nodes):" + sigParts.joined(separator: "/"), dots, Int(Date().timeIntervalSince(started) * 1000))
    }

    /// 元素上的数字：label、identifier、value 都看，允许 `keypad-1` 这类前缀写法。
    private static func digitFrom(label: String, identifier: String, value: String) -> String? {
        for text in [label, identifier, value] {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.count == 1, let ch = trimmed.first, ch.isNumber { return String(ch) }
            let lower = trimmed.lowercased()
            for prefix in ["keypad-", "keypad_", "key-", "key_", "passcode-", "passcode_",
                           "passcodekey-", "passcodekey_", "digit-", "digit_", "num-", "num_"] {
                guard lower.hasPrefix(prefix) else { continue }
                let rest = String(lower.dropFirst(prefix.count))
                if rest.count == 1, let ch = rest.first, ch.isNumber { return String(ch) }
            }
        }
        return nil
    }

    /// 按屏幕坐标逐点点击。合成连点失败时的回退路径。
    private func tapPoints(_ points: [CGPoint], on springboard: XCUIApplication, gap: TimeInterval = 0.10) {
        for p in points {
            let c = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                .withOffset(CGVector(dx: p.x, dy: p.y))
            c.tap()
            Thread.sleep(forTimeInterval: gap)
        }
    }

    private func waitFor(_ seconds: TimeInterval, until predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if predicate() { return true }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return predicate()
    }
}