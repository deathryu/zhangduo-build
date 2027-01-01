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
    static var tapGap: Double { d("unlock_tap_gap_s", 0.08, 0.02, 0.60) }
    /// 合成连点后等多久看锁屏有没有解开，没解开就回退到逐点坐标点。
    static var tapVerify: Double { d("unlock_tap_verify_s", 1.2, 0.2, 6) }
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
    }

    private static func r2(_ v: Double) -> String {
        String(format: "%.2f", v)
    }
}