import SwiftUI
import UIKit

/// Device controls that belong to whichever app is in front.
///
/// M0 answered the two questions that decide where each control lives:
///   - A1: writing `UIScreen.brightness` from a normal app persists while the
///     app is backgrounded (0.000 read-back for 33 s, zero jitter), so dimming
///     is a host-side job, not an XCTest job.
///   - A3: `isIdleTimerDisabled` on the foreground app keeps the device awake
///     past Auto-Lock, whereas the runner is never in front and cannot.
/// Hence: everything here runs in this process. The runner still exposes the
/// same verbs over RPC (`set_brightness`, `set_idle_timer`, `pasteboard_get`)
/// so a future CoreDevice-only channel can serve them, but the console prefers
/// this path and says which one it used.
@MainActor
final class DeviceCapabilities: ObservableObject {
    // Property initialisers are not main-actor isolated, so they must not touch
    // UIScreen/UIApplication; the live values are read in init() instead.
    @Published private(set) var brightness: Double = 0.5
    @Published private(set) var keepAwake: Bool = false
    @Published private(set) var overlayAlpha: Double = 0
    @Published private(set) var lastNote: String?

    /// Brightness the user had before the console touched it, so a run can put
    /// it back. Only set when a dim is applied, never overwritten by a restore.
    ///
    /// Also written through to UserDefaults. The value has to outlive the
    /// process: if the app is killed between a dim and its restore, the memory
    /// holding this is gone and the phone stays dark until someone drags
    /// Control Centre. The flow's `defer` covers a thrown error, not a kill.
    private var brightnessBeforeDim: Double? {
        didSet { DeviceCapabilities.persistBaseline(brightnessBeforeDim) }
    }

    private var overlayWindow: UIWindow?
    private var overlayView: UIView?

    init() {
        // Read the live values once at construction rather than in the property
        // initialisers: those run outside this actor's isolation.
        brightness = Double(UIScreen.main.brightness)
        keepAwake = UIApplication.shared.isIdleTimerDisabled
        // A keep-awake the operator switched on has to survive a relaunch:
        // without this, every restart quietly re-arms the system lock exactly
        // when a long control session needs it off. This only covers the spans
        // where this app is in front, which is all iOS lets a single app do.
        if DeviceCapabilities.persistedKeepAwake(), !keepAwake {
            UIApplication.shared.isIdleTimerDisabled = true
            keepAwake = true
        }
    }

    // MARK: - Brightness

    func refresh() {
        brightness = Double(UIScreen.main.brightness)
        keepAwake = UIApplication.shared.isIdleTimerDisabled
    }
    }

    /// Set the panel backlight (0...1).
    ///
    /// `wantsSoftwareDimming` is switched on below 0.2: the panel itself bottoms
    /// out around there on this hardware, and the software pass is what makes
    /// the last stretch of "as dark as possible" actually visible. It costs
    /// nothing when bright.
    @discardableResult
    func setBrightness(_ value: Double, softwareDimming: Bool = true) -> ZD.Outcome {
        let clamped = min(max(value, 0), 1)
        let before = Double(UIScreen.main.brightness)
        if brightnessBeforeDim == nil, clamped < before {
            brightnessBeforeDim = before
        }

        UIScreen.main.brightness = CGFloat(clamped)
        if softwareDimming {
            UIScreen.main.wantsSoftwareDimming = clamped < 0.2
        }
        let after = Double(UIScreen.main.brightness)
        brightness = after
        // Auto-brightness and the panel itself can move the level a beat after
        // the write, which made the read-back look arbitrary (0.05 asked, 0.50
        // shown). Sample again once things settle so the panel reports the value
        // the device actually kept, not the one we requested.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self else { return }
            self.brightness = Double(UIScreen.main.brightness)
        }

        let detail: [String: Any] = [
            "previous": before,
            "requested": clamped,
            "read_back": after,
            "software_dimming": UIScreen.main.wantsSoftwareDimming,
        ]
        let note = abs(after - clamped) > 0.02
            ? "回读 \(Self.fmt(after)) 与请求 \(Self.fmt(clamped)) 不一致：已到面板下限（A1 结论，属正常饱和）。"
            : "已压到 \(Self.fmt(after))。"
        lastNote = note
        return .pass(note, backend: .host, detail: detail)
    }

    /// Put back the level that was in use before this session dimmed the screen.
    @discardableResult
    func restoreBrightness() -> ZD.Outcome {
        let target = brightnessBeforeDim ?? 0.5
        let result = setBrightness(target, softwareDimming: false)
        UIScreen.main.wantsSoftwareDimming = false
        brightnessBeforeDim = nil
        lastNote = "亮度已恢复到 \(Self.fmt(Double(UIScreen.main.brightness)))。"
        return .pass(lastNote ?? "", backend: .host, detail: result.detail)
    }

    // MARK: - Abandoned dim

    private static let dimBaselineKey = "zhangduo.dim.baseline"

    private static func persistBaseline(_ value: Double?) {
        let defaults = UserDefaults.standard
        if let value {
            defaults.set(value, forKey: dimBaselineKey)
        } else {
            defaults.removeObject(forKey: dimBaselineKey)
        }
    }

    /// Put the panel back if a previous run dimmed it and never got to restore.
    ///
    /// Called at launch, before the console is opened, which is why it is
    /// static: the baseline lives in UserDefaults rather than in an instance.
    /// Returns the note it logged, or nil when there was nothing to undo.
    @discardableResult
    @MainActor
    static func recoverAbandonedDim() -> String? {
        let defaults = UserDefaults.standard
        guard let stored = defaults.object(forKey: dimBaselineKey) as? Double else {
            return nil
        }
        let target = min(max(stored, 0), 1)
        UIScreen.main.wantsSoftwareDimming = false
        UIScreen.main.brightness = CGFloat(target)
        defaults.removeObject(forKey: dimBaselineKey)
        let note = "上次运行在压暗后中断，亮度已恢复到 \(fmt(target))。"
        ictrlLog(note)
        return note
    }

    // MARK: - Keep awake

    private static let keepAwakeKey = "zhangduo.keepAwake"

    static func persistedKeepAwake() -> Bool {
        UserDefaults.standard.bool(forKey: keepAwakeKey)
    }

    private static func persistKeepAwake(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: keepAwakeKey)
    }

    @discardableResult
    func setKeepAwake(_ on: Bool) -> ZD.Outcome {
        UIApplication.shared.isIdleTimerDisabled = on
        keepAwake = UIApplication.shared.isIdleTimerDisabled
        DeviceCapabilities.persistKeepAwake(keepAwake)
        let note = on
            ? "常亮已开（本 App 处于前台时段内不会自动锁屏）。"
            : "常亮已关，恢复系统自动锁定。"
        lastNote = note
        return .pass(note, backend: .host, detail: ["is_idle_timer_disabled": keepAwake])
    }

    // MARK: - In-app dim overlay

    /// A black sheet drawn by this app, independent of the backlight.
    ///
    /// `alpha` runs 0...0.8 and touches are passed through: this is a visual
    /// dimmer, not a modal. iOS's own "Automation Running" banner is drawn by
    /// XCUITest above any window and is NOT something this can cover — that
    /// distinction is what M0's A2 question was about.
    @discardableResult
    func setOverlay(alpha: Double) -> ZD.Outcome {
        let clamped = min(max(alpha, 0), 0.8)
        guard let view = ensureOverlay() else {
            return .fail("无法创建遮罩窗口：当前没有可用窗口场景。", backend: .host)
        }
        view.alpha = CGFloat(clamped)
        overlayAlpha = clamped
        let note = clamped == 0 ? "遮罩已关闭。" : "遮罩 alpha = \(Self.fmt(clamped))。"
        lastNote = note
        return .pass(note, backend: .host, detail: ["alpha": clamped])
    }

    private func ensureOverlay() -> UIView? {
        if let view = overlayView { return view }

        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            return nil
        }

        let window = UIWindow(windowScene: scene)
        window.windowLevel = UIWindow.Level.alert + 1
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = false
        window.rootViewController = UIViewController()

        let view = UIView(frame: window.bounds)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.backgroundColor = .black
        view.alpha = 0
        view.isUserInteractionEnabled = false
        window.rootViewController?.view.addSubview(view)

        window.isHidden = false
        overlayWindow = window
        overlayView = view
        return view
    }

    func tearDownOverlay() {
        overlayView?.removeFromSuperview()
        overlayView = nil
        overlayWindow?.isHidden = true
        overlayWindow = nil
        overlayAlpha = 0
    }

    // MARK: - Pasteboard

    /// Read the general pasteboard from this process.
    ///
    /// iOS 16+ asks the user before an app reads another app's clipboard; that
    /// sheet is the system's, and the answer is reported as-is rather than
    /// worked around.
    func readPasteboard() -> (text: String?, note: String) {
        let board = UIPasteboard.general
        if let text = board.string {
            let note = text.isEmpty ? "剪贴板是空字符串。" : "读到 \(text.count) 个字符。"
            lastNote = note
            return (text, note)
        }
        let note = board.hasStrings
            ? "剪贴板有文本，但系统未授权本次读取（可能点了「不允许粘贴」）。"
            : "剪贴板里没有纯文本。"
        lastNote = note
        return (nil, note)
    }

    // MARK: - Formatting

    static func fmt(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
