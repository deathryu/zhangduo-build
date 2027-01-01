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
            out["screen_black"] = .bool(luma < 0.06)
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
        if let luma = averageLuma(), luma < 0.06 {
            monitor.wakeScreen()
            trail.append("woke-screen")
            Thread.sleep(forTimeInterval: 0.35)
        }

        // 2) 上滑到密码键盘。
        //
        // 每一次查询都是一整棵树，反复查会把预算吃光：1.0.45 就是两轮
        // `waitFor` 轮询把 7.7~8.6 秒花在查询上，人眼看着键盘弹出来又自己收回去。
        // 这里改成滑一次、等一次、查一次，最多两次。
        iCTRLUITests.logBuffer.append("🔓 unlock stage: keypad")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        var keys = passcodeKeys(springboard)
        var swipes = 0
        while keys.isEmpty && swipes < 2 {
            swipeUpOnLockScreen(springboard)
            swipes += 1
            trail.append("swipe-up")
            Thread.sleep(forTimeInterval: swipes == 1 ? 0.35 : 0.50)
            // 滑动期间屏幕自己熄了就补一次点亮：黑着屏上滑不生效。
            if let luma = averageLuma(), luma < 0.06 {
                monitor.wakeScreen()
                trail.append("woke-screen-again")
                Thread.sleep(forTimeInterval: 0.30)
            }
            keys = passcodeKeys(springboard, deep: swipes == 2)
        }
        if keys.isEmpty {
            // 这期间手机可能被 Face ID 或人解开了：先复核，别把已经解开说成没键盘。
            if !monitor.refreshLockState() {
                return (reply(true, true, "unlocked",
                    "The screen was unlocked before any keypad appeared (Face ID, or someone unlocked it), so no digits were typed.",
                    extra: ["swipes": .int(swipes), "key_mode": .string("none")]), nil)
            }
            let nodes = treeNodes(springboard)
            return (reply(true, false, "no_keypad",
                nodes == 0
                    ? "SpringBoard's accessibility tree came back empty (\(nodes) nodes), so the keypad could not be seen at all: this is a snapshot-visibility problem, not a key-name mismatch. Nothing was typed."
                    : "The keypad is not in the tree we can see (\(nodes) nodes visible): either the swipe did not reach it, the keys carry no digit in label/identifier/value, or this is not the plain numeric passcode screen. Nothing was typed; screen_digest lists what the tree did contain.",
                extra: ["swipes": .int(swipes),
                        "tree_nodes": .int(nodes),
                        "screen_digest": .array(screenDigest(springboard))]), nil)
        }

        // 3) 按键。密码只在内存里过一遍，不进 trail、不进日志。
        //    优先用坐标一次合成连点：一个事件记录里排完 6 下，比逐个元素 tap
        //    少 5 次 testmanagerd 往返（每次约 0.3s）。这是把总耗时压进调用方
        //    6 秒超时的关键。合成事件若锁屏不收，回退逐个元素 tap，与旧版一致。
        iCTRLUITests.logBuffer.append("🔓 unlock stage: type")
        // 按键前先看一眼时间：调用方 6 秒就超时，晚于这个点再按键，
        // 结果只会变成一个 TIMEOUT，等于白解。这里提前收尾，把做到哪一步说清楚。
        let usedBeforeTyping = Date().timeIntervalSince(startedAt)
        if usedBeforeTyping > 4.6 {
            if !monitor.refreshLockState() {
                return (reply(true, true, "unlocked",
                    "The screen got unlocked while the keypad was being located, so no digits were typed.",
                    extra: ["key_mode": .string("none")]), nil)
            }
            return (reply(true, false, "running_late",
                "Ran out of the caller's time budget before typing: \(Int(usedBeforeTyping * 1000)) ms already spent finding the keypad. Nothing was typed. Call again: the keypad is usually still up the second time, and a repeat call spends far less on the swipe.",
                extra: ["stage": .string("before-type"), "key_mode": .string("none")]), nil)
        }
        var keyPoints: [CGPoint] = []
        for ch in password {
            guard let key = keys[String(ch)] else {
                return (reply(true, false, "key_missing",
                    "The keypad has no '\(ch)' key, so this passcode screen is not a plain numeric keypad. Stopped after \(keyPoints.count) keys.",
                    extra: ["digits_entered": .int(keyPoints.count)]), nil)
            }
            keyPoints.append(CGPoint(x: key.frame.midX, y: key.frame.midY))
        }
        var tapped = 0
        var keyMode = "sequence"
        let keyPad = FastActionHandler(app: springboard)
        if keyPad.tapSequence(keyPoints, gap: 0.08) {
            tapped = keyPoints.count
            // 合成连点没有回执：等一小会儿看锁屏有没有解除，没解除就当没送达。
            if !waitFor(1.2, until: { !monitor.refreshLockState() }) {
                keyMode = "element"
                tapped = 0
                for ch in password {
                    guard let key = keys[String(ch)] else { break }
                    key.tap()
                    tapped += 1
                    Thread.sleep(forTimeInterval: 0.10)
                }
            }
        } else {
            keyMode = "element"
            for ch in password {
                guard let key = keys[String(ch)] else { break }
                key.tap()
                tapped += 1
                Thread.sleep(forTimeInterval: 0.10)
            }
        }
        trail.append("tapped")

        // 4) 等锁屏解除。iOS 在最后一位就自动提交，这里只是等结果。
        iCTRLUITests.logBuffer.append("🔓 unlock stage: wait-unlock")
        let unlocked = waitFor(2.5) { !monitor.refreshLockState() }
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
        if let luma = averageLuma(), luma < 0.06 {
            monitor.wakeScreen()
            trail.append("woke-screen-final")
        }
        let failures = vault.noteFailure()
        iCTRLUITests.logBuffer.append("🔒 unlock_now failed (\(failures)/\(UnlockVault.maxFailures))")
        return (reply(true, false, "wrong_password",
            "Typed \(tapped) digits and the screen stayed locked. That is \(failures) of \(UnlockVault.maxFailures) allowed failures; the count resets on a successful unlock or on set_unlock_password.",
            extra: ["digits_entered": .int(tapped), "key_mode": .string(keyMode)]), nil)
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
    private func swipeUpOnLockScreen(_ springboard: XCUIApplication) {
        let start = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
        let end = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// 锁屏密码键盘的数字键，按 label 收成 [数字: 元素]。
    ///
    /// 只认 `buttons` 是不够的：锁屏密码键盘的数字键很可能落在
    /// `XCUIElementTypeKey`，而 `buttons` 一个都匹配不到——人眼看见键盘弹出来、
    /// 返回却是 `no_keypad`，就是这个原因。这里按代价递增分三轮：
    ///
    /// 1. `keys` + `buttons` 按 label 精确匹配（系统侧过滤，最快）；
    /// 2. 两类全量遍历，label / identifier / value 三者都认（identifier 形如
    ///    `keypad-1` 也能取到数字）；
    /// 3. `deep` 为真时才扫 `otherElements`——它最慢，只在前面都没结果时走。
    private func passcodeKeys(_ springboard: XCUIApplication, deep: Bool = false) -> [String: XCUIElement] {
        let digits = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
        var map: [String: XCUIElement] = [:]

        func harvest(_ pool: XCUIElementQuery) {
            for element in pool.allElementsBoundByIndex {
                guard let digit = ActionHandler.digitOf(element) else { continue }
                if map[digit] == nil { map[digit] = element }
            }
        }

        let predicate = NSPredicate(format: "label IN %@", digits)
        harvest(springboard.keys.matching(predicate))
        harvest(springboard.buttons.matching(predicate))
        if map.count >= 10 { return map }

        harvest(springboard.keys)
        harvest(springboard.buttons)
        if map.count >= 10 || !deep { return map }

        harvest(springboard.otherElements)
        if map.count >= 10 { return map }

        // 最后一张网：不限类型全扫一遍。只在前面都没凑齐时走，锁屏页元素不多。
        for element in springboard.descendants(matching: .any).allElementsBoundByIndex {
            guard let digit = ActionHandler.digitOf(element) else { continue }
            if map[digit] == nil { map[digit] = element }
        }
        return map
    }

    /// 元素上的数字：label、identifier、value 都看。
    /// identifier 允许 `keypad-1` / `PasscodeKey3` 这类前缀写法。
    private static func digitOf(_ element: XCUIElement) -> String? {
        let candidates = [element.label, element.identifier, (element.value as? String) ?? ""]
        for text in candidates {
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

    /// SpringBoard 这棵树里有几个节点。为 0 说明快照根本没覆盖锁屏键盘，
    /// 那是「读不到」而不是「键位对不上」，两种修法完全不同，所以单独报出来。
    private func treeNodes(_ springboard: XCUIApplication) -> Int {
        springboard.descendants(matching: .any).count
    }

    /// 失败时把屏上有字的东西摘要几条回去：下次不用再猜键盘长什么样。
    private func screenDigest(_ springboard: XCUIApplication, limit: Int = 24) -> [JSONValue] {
        var out: [JSONValue] = []
        for element in springboard.descendants(matching: .any).allElementsBoundByIndex {
            if out.count >= limit { break }
            let label = element.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let ident = element.identifier
            let value = (element.value as? String) ?? ""
            if label.isEmpty && ident.isEmpty && value.isEmpty { continue }
            let frame = element.frame
            out.append(.object([
                "label": .string(String(label.prefix(24))),
                "id": .string(String(ident.prefix(32))),
                "value": .string(String(value.prefix(16))),
                "y": .int(Int(frame.midY))
            ]))
        }
        return out
    }

    /// 轮询到条件成立或超时。返回最终判定，不是「等到超时就算成功」。
    private func waitFor(_ seconds: TimeInterval, until predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if predicate() { return true }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return predicate()
    }
}