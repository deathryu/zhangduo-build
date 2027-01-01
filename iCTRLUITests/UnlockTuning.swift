import Foundation

/// 解锁流程的可调参数。
///
/// 为什么要有这一层：2027-01-01 老马定的口径是「以后所有功能测试都改为 App 内调参数，
/// 不要调一下就出一个新安装包」。所以上滑的起终点/时长这类数值不再写死在代码里，
/// 全部读 UserDefaults。
///
/// 存储与 `ActionHandler.configKeyPrefix`（`zhangduo.cfg.`）同一个命名空间，
/// 于是 `config.get` / `config.set` 天然就能读写这些键、带上下限校验；
/// 主 App 的「解锁参数」页走的也是这两条 RPC。改完下一次 `unlock_now` 立即生效。
///
/// 注意：这里全部是计算属性，每次读都回 UserDefaults 取。不能用 `static let`，
/// 那样第一次读到的值会被缓存住，之后改配置就不生效了。
enum UnlockTuning {

    static let prefix = "zhangduo.cfg."

    // MARK: - 上滑手势

    /// 起点/终点用 SpringBoard 的归一化坐标（0~1），不依赖任何 App 的 viewport。
    ///
    /// 1.0.47 的取值是 0.92→0.35、按住 0.05 秒快拖。老马真机看到的
    /// 「上划没有到位、直接掉回去」就是这套值：距离短、速度又快，系统判成回弹。
    static var swipeFromX: Double { d("unlock_swipe_from_x", 0.50, 0, 1) }
    static var swipeFromY: Double { d("unlock_swipe_from_y", 0.88, 0, 1) }
    static var swipeToX: Double { d("unlock_swipe_to_x", 0.50, 0, 1) }
    static var swipeToY: Double { d("unlock_swipe_to_y", 0.15, 0, 1) }
    /// 起手按住多久才开始拖。太短会被当成轻扫。
    static var swipeHold: Double { d("unlock_swipe_hold_s", 0.12, 0, 1.5) }
    /// 拖到终点后再按住多久才抬手，等同于真人「滑到位停一下」。
    static var swipeHoldEnd: Double { d("unlock_swipe_hold_end_s", 0.15, 0, 1.5) }
    /// 拖拽速度档：0 慢、1 默认、2 快。
    static var swipeVelocity: Int { i("unlock_swipe_velocity", 0, 0, 2) }
    /// 第 2 次及以后，每次把终点再往上抬多少，用来兜「差一点没滑到」。
    static var swipeRetryLift: Double { d("unlock_swipe_retry_lift", 0.10, 0, 0.30) }
    /// 滑完等多久再读一次快照。
    static var swipeGap: Double { d("unlock_swipe_gap_s", 0.50, 0.05, 3) }
    /// 最多滑几次。
    static var swipeMax: Int { i("unlock_swipe_max", 3, 0, 5) }

    // MARK: - 盲点键盘

    /// 1 = 不读元素树，按下面的网格直接点；0 = 老的「先找数字元素」路径。
    ///
    /// 为什么要有这条：2027-01-01 真机实测，密码键盘在 secure 上下文里，
    /// SpringBoard 的快照一个 digit 元素都不暴露——树里有 179 / 213 / 213 / 347 个
    /// 节点，`screen_digest` 全是锁屏页或通知中心，从来没有数字 label。
    /// 可是截图能截到键盘、人眼也看得到。所以「找不到键盘」不是命名问题，
    /// 是它压根不在可读树里；继续调手势或加命名前缀都是白费。
    /// 1 = 只验证「上滑后确实到了密码页 + 坐标算得对」，不输入、不计失败。
    static var keypadBlind: Int { i("unlock_keypad_blind", 1, 0, 1) }
    static var dryRun: Int { i("unlock_dry_run", 0, 0, 1) }
    /// 第 1 列（1/4/7）圆心的 x，屏幕点、左上原点。
    static var keypadLeftX: Double { d("unlock_keypad_left_x", 99.0, 0, 4000) }
    /// 列间距，三列等距。
    static var keypadColGap: Double { d("unlock_keypad_col_gap", 101.7, 0, 1000) }
    /// 第 1 行（1/2/3）圆心的 y。
    static var keypadTopY: Double { d("unlock_keypad_top_y", 341.0, 0, 6000) }
    /// 行间距，四行等距：341 + 3×95.7 = 628.1，与实测 0 键的 628.0 对得上。
    static var keypadRowGap: Double { d("unlock_keypad_row_gap", 95.7, 0, 1000) }

    // MARK: - 唤醒与时间预算

    /// 按电源键点亮后等多久再上滑。
    static var wakeSettle: Double { d("unlock_wake_settle_s", 0.35, 0, 2) }
    /// 平均亮度低于这个值就当屏幕是黑的（0~0.5）。
    static var wakeLuma: Double { d("unlock_wake_luma", 0.06, 0, 0.5) }
    /// 找键盘阶段的总时间闸：超过就带着诊断返回，不让调用方等到超时后才收到结果。
    static var snapshotGate: Double { d("unlock_snapshot_gate_s", 4.0, 1, 15) }
    /// 找键盘花了这么久还没进到按键阶段就不按了——按下去只会落在调用方已经放弃之后。
    static var typeDeadline: Double { d("unlock_type_deadline_s", 4.6, 1, 20) }

    // MARK: - 按键与等待

    /// 相邻两位密码之间的间隔。
    /// 同一位号码连续出现时的间隔。合成连点会把两次同位置点击判成双击，双击只算一次输入。
    static var tapGap: Double { d("unlock_tap_gap_s", 0.08, 0.02, 0.60) }
    static var tapSameGap: Double { d("unlock_tap_same_gap_s", 0.45, 0.05, 1.50) }
    /// 合成连点后等多久看锁屏有没有解开，没解开就回退到逐点坐标点。
    /// 1 = 每点一位回读一次圆点数，写进日志和返回；0 = 不回读，省时间。
    static var tapVerify: Double { d("unlock_tap_verify_s", 1.2, 0.2, 6) }
    static var tapProbe: Int { i("unlock_tap_probe", 1, 0, 1) }
    /// 最后一位输完后等多久判定解锁结果。
    static var unlockWait: Double { d("unlock_wait_s", 2.5, 0.3, 10) }

    // MARK: - 读取（每次回 UserDefaults 取，不做缓存）

    static func d(_ key: String, _ def: Double, _ lo: Double, _ hi: Double) -> Double {
        guard let raw = UserDefaults.standard.object(forKey: prefix + key) else { return def }
        let v: Double
        if let n = raw as? NSNumber {
            v = n.doubleValue
        } else if let s = raw as? String, let parsed = Double(s) {
            v = parsed
        } else {
            return def
        }
        if v.isNaN || v.isInfinite { return def }
        return Swift.min(Swift.max(v, lo), hi)
    }

    static func i(_ key: String, _ def: Int, _ lo: Int, _ hi: Int) -> Int {
        Int(d(key, Double(def), Double(lo), Double(hi)).rounded())
    }

    /// 一行参数摘要，写进 `🔓` 日志：回传问题时不用再猜当时用的是哪套值。
    static func summary() -> String {
        let names = ["slow", "default", "fast"]
        let vi = Swift.min(Swift.max(swipeVelocity, 0), 2)
        return "from=(\(r2(swipeFromX)),\(r2(swipeFromY))) to=(\(r2(swipeToX)),\(r2(swipeToY)))"
            + " hold=\(r2(swipeHold)) end=\(r2(swipeHoldEnd)) v=\(names[vi])"
            + " lift=\(r2(swipeRetryLift)) gap=\(r2(swipeGap)) max=\(swipeMax)"
            + " blind=\(keypadBlind) grid=\(r2(keypadLeftX))/\(r2(keypadColGap))/\(r2(keypadTopY))/\(r2(keypadRowGap))"
    }

    private static func r2(_ v: Double) -> String {
        String(format: "%.2f", v)
    }
}