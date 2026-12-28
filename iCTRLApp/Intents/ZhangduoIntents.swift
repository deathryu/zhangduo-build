import AppIntents
import Foundation
import UIKit

// MARK: - Shared probe

/// The runner's port, kept here so the intents ask the same address the UI
/// polls. 8210 because iCTRL and the runner used to collide on 8200.
private let zhangduoRunnerPort = 8210

/// "Is the automation server up", asked the same way the app asks it: an
/// unauthenticated `GET /schema` on loopback. The runner is a separate process,
/// so nothing local can answer this.
enum RunnerHealth {
    static func check(port: Int = zhangduoRunnerPort) async -> (running: Bool, detail: String) {
        guard let url = URL(string: "http://127.0.0.1:\(port)/schema") else { return (false, "") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return (false, "") }
            let version = json["server_version"] as? String ?? "?"
            let methods = (json["methods"] as? [Any])?.count ?? 0
            return (true, "，版本 \(version)，\(methods) 个方法")
        } catch {
            return (false, "")
        }
    }
}

// MARK: - Intents

/// Answers "is the runner up" without opening the app — the first thing worth
/// having on the lock screen / in a shortcut.
struct RunnerStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "查询 Runner 状态"
    static var description = IntentDescription("查询本机掌舵自动化 Runner 是否在跑，以及它的版本和方法数。")
    /// Nothing to show: a dialog is enough, and staying in the background keeps
    /// the shortcut usable from the Control Center.
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (running, detail) = await RunnerHealth.check()
        let text = running
            ? "Runner 在跑：127.0.0.1:\(zhangduoRunnerPort)\(detail)"
            : "Runner 没在跑：127.0.0.1:\(zhangduoRunnerPort) 无响应。"
        return .result(dialog: "\(text)")
    }
}

/// Starts the runner through the same URL the app's Start button uses, so the
/// two can never drift apart.
struct StartRunnerIntent: AppIntent {
    static var title: LocalizedStringResource = "启动 Runner"
    static var description = IntentDescription("拉起本机的自动化 Runner。iOS 会要求一次自动化授权密码，这是系统行为，不是 App 密码。")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let url = URL(string: "zhangduo://start?callback=zhangduo-app://started") else {
            return .result(dialog: "启动地址无效。")
        }
        await MainActor.run {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        return .result(dialog: "已请求启动 Runner。若弹出密码，那是 iOS 的自动化授权密码，不是 App 密码。")
    }
}

struct StopRunnerIntent: AppIntent {
    static var title: LocalizedStringResource = "停止 Runner"
    static var description = IntentDescription("停止本机的自动化 Runner。")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let url = URL(string: "zhangduo://stop?callback=zhangduo-app://stopped") else {
            return .result(dialog: "停止地址无效。")
        }
        await MainActor.run {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        return .result(dialog: "已请求停止 Runner。")
    }
}

// MARK: - Shortcuts surface

/// Without this the intents only exist in code; this is what puts them in the
/// Shortcuts app — and therefore in the Control Center, which can host any
/// shortcut as a one-tap button.
struct ZhangduoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RunnerStatusIntent(),
            phrases: ["用\(.applicationName)查 Runner 状态",
                      "\(.applicationName)Runner 状态"],
            shortTitle: "Runner 状态",
            systemImageName: "antenna.radiowaves.left.and.right"
        )
        AppShortcut(
            intent: StartRunnerIntent(),
            phrases: ["用\(.applicationName)启动 Runner",
                      "\(.applicationName)启动 Runner"],
            shortTitle: "启动 Runner",
            systemImageName: "play.circle"
        )
        AppShortcut(
            intent: StopRunnerIntent(),
            phrases: ["用\(.applicationName)停止 Runner",
                      "\(.applicationName)停止 Runner"],
            shortTitle: "停止 Runner",
            systemImageName: "stop.circle"
        )
    }
}
