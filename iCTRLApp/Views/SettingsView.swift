import SwiftUI
import UIKit

/// The app's home screen.
///
/// Note what this app is NOT: automation runs in the XCUITest runner, a separate
/// process. This app can't serve RPC itself, so it doesn't try — it reports
/// whether the runner is able to launch (the DDI check) and offers a button that
/// launches it via `zhangduo://start`.
struct SettingsView: View {
    @EnvironmentObject var appState: AppState

    /// Re-probed whenever the view appears rather than held in AppState: the DDI
    /// can be unmounted while the app sits in the background, so a value cached
    /// at launch goes stale silently.
    @State private var ddi = DeveloperDiskImage.status()
    @State private var launchFailed = false
    @State private var showMountSheet = false
    @StateObject private var runner = RunnerStatus(port: 8210)
    @EnvironmentObject private var runnerAdmin: RunnerAdmin
    @State private var logCount = AppLog.allFiles().count
    /// Last probe of the loopback channel; nil means "not asked yet".
    @State private var loopbackProbe: LoopbackProbe?
    @State private var loopbackChecking = false


    /// The runner registers this scheme; opening it starts the automation server.
    ///
    /// `callback` asks the runner to bounce back to us once it has decided
    /// whether the server came up, appending `status` and `address`. Without it
    /// the user is left in the runner — a blank XCTest app with nothing to show
    /// — wondering whether anything happened.
    /// e.g. "1.0.2 (3)" — marketing version plus build number. The build number moves
    /// on every ship, so two IPAs of the same marketing version are still
    /// distinguishable from inside the app — and from /whoami, which reports the
    /// same pair as app_version.
    static var appVersionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private static let runnerURL = URL(string: "zhangduo://start?callback=zhangduo-app://started")!

    /// Fallback for stopping when this app is not paired with the runner: the
    /// runner then asks for confirmation on the device (any app can open this
    /// URL). Paired, the app stops it with `config{stop_server:true}` instead.
    private static let runnerStopURL = URL(string: "zhangduo://stop?callback=zhangduo-app://stopped")!

    /// The loopback download link used to be a hard-coded LocalDevVPN id. That
    /// app is off the App Store and the id now dead-ends, so the link belongs to
    /// the selected provider (`LoopbackKind.storeURL`) — and a delisted provider
    /// offers a working alternative instead of a broken link.

    /// StikDebug mounts the DDI on-device. It registers both `stikdebug://` and
    /// the legacy `stikjit://`; bare scheme just opens the app.
    private static let stikDebugURL = URL(string: "stikdebug://")!
    /// Used when StikDebug isn't installed — it's sideload-only, never on the
    /// App Store, so the fallback is its distribution site.
    private static let stikDebugSiteURL = URL(string: "https://stikdebug.xyz")!

    var body: some View {
        List {
            // The gauge on the home screen reaches the console, but this page is
            // where anyone hunting for brightness / 49152 already looks -- and it
            // is what the app used to open on. A direct row costs one line.
            Section {
                NavigationLink {
                    ConsoleView()
                } label: {
                    Label("掌舵控制台", systemImage: "gauge.with.dots.needle.bottom.50percent")
                }
            } header: {
                Text("控制台")
            }
            requirementsSection

            // Fallback only. The in-app mount above does the same job without
            // leaving iCTRL; StikDebug stays listed because it is the
            // battle-tested implementation this port is based on, and is worth
            // trying if our mount fails on a device we haven't seen.
            if !ddi.isMounted {
                Section {
                    if let loopbackStore = LoopbackSettings.provider.storeURL {
                        HelperRow(
                            index: 1,
                            title: LoopbackSettings.provider.displayName,
                            detail: "Required either way — it makes this device's debug service "
                                  + "reachable. " + LoopbackSettings.provider.setupHint,
                            actionTitle: "获取",
                            url: loopbackStore
                        )
                    } else {
                        HelperRow(
                            index: 1,
                            title: LoopbackSettings.provider.displayName + "（已下架）",
                            detail: LoopbackSettings.provider.setupHint,
                            actionTitle: "改用 Clash Mi",
                            url: LoopbackKind.clashMi.storeURL
                               ?? URL(string: "https://apps.apple.com/cn/search?term=Clash%20Mi")!
                        )
                    }
                    HelperRow(
                        index: 2,
                        title: "StikDebug",
                        detail: "An alternative mounter, if the in-app one fails. Sideload from stikdebug.xyz — it isn't on the App Store.",
                        actionTitle: "Open",
                        url: Self.stikDebugURL,
                        fallbackURL: Self.stikDebugSiteURL
                    )
                } header: {
                    Text(L10n.t(.alternativeSection))
                } footer: {
                    Text(L10n.t(.alternativeFooter))
                }
            }

            if launchFailed {
                Section {
                    Label {
                        Text("打不开 Runner。请先在 BariStore（或 SideStore）里安装并打开 zhangduoUITests-Runner，然后重试。")
                            .font(.footnote)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                    }
                }
            }

            Section {
                NavigationLink {
                    ManualView()
                        .environmentObject(appState)
                } label: {
                    Label("使用说明", systemImage: "book")
                }
                NavigationLink {
                    ScriptsView()
                        .environmentObject(appState)
                } label: {
                    Label("脚本清单", systemImage: "scroll")
                }
                // 解锁流程的可调参数（1.0.48 起）：调参不出包，改完下一次 unlock_now 生效。
                NavigationLink {
                    UnlockTuningView()
                } label: {
                    Label("解锁参数", systemImage: "slider.horizontal.3")
                }
            }

            loopbackSection

            swiptSection

            serverSection

            deviceSection

            Section {
                HStack {
                    Text(L10n.t(.versionLabel))
                    Spacer()
                    Text(verbatim: Self.appVersionText)
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text(L10n.t(.protocolLabel))
                    Spacer()
                    Text("JSON-RPC 2.0")
                        .foregroundColor(.secondary)
                }
                NavigationLink {
                    LogListView()
                } label: {
                    HStack {
                        Text(L10n.t(.logsLabel))
                        Spacer()
                        Text(verbatim: "\(logCount)")
                            .foregroundColor(.secondary)
                    }
                }
            } header: {
                Text(L10n.t(.aboutSection))
            } footer: {
                // The mount runs through a Rust FFI that aborts rather than
                // throws, so when it fails the log is often the only artifact
                // besides a crash report — and it can be shared from here.
                Text(L10n.t(.logsFooter))
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            ddi = DeveloperDiskImage.status()
            logCount = AppLog.allFiles().count
            runner.startPolling()
            probeLoopback()
        }
        .onDisappear { runner.stopPolling() }
        .onOpenURL { url in
            // The runner bounced back: zhangduo-app://started?status=…&address=…
            guard url.scheme == "zhangduo-app" else { return }
            // zhangduo-app://started or zhangduo-app://stopped
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let status = items.first { $0.name == "status" }?.value
            launchFailed = (status == "failed")
            // Trust the probe over the reported status — by the time we're back,
            // asking the server directly is both cheap and authoritative.
            Task { await runner.check() }
        }
        .sheet(isPresented: $showMountSheet, onDismiss: {
            // Re-probe: a successful mount changes what the status row should say.
            ddi = DeveloperDiskImage.status()
        }) {
            DDIMountView()
        }
    }

    // MARK: - Loopback channel

    /// Which app publishes this device's debug service, the experimental switch
    /// that tries to do without one, and what the channel answers right now.
    private var loopbackSection: some View {
        Section {
            Picker("回环来源", selection: Binding(
                get: { LoopbackSettings.provider },
                set: { LoopbackSettings.provider = $0; probeLoopback() }
            )) {
                ForEach(LoopbackKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }

            HStack {
                Text("探测结果")
                Spacer()
                HStack(spacing: 6) {
                    if loopbackChecking {
                        ProgressView().controlSize(.small)
                    } else {
                        Circle()
                            .fill(loopbackProbe == .reachable ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                    }
                    Text(loopbackText).foregroundColor(.secondary)
                }
            }

            HStack {
                Text("服务地址")
                Spacer()
                Text(verbatim: LoopbackSettings.addressText)
                    .font(.system(.body, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            Toggle("实验性：直连 127.0.0.1:49152", isOn: Binding(
                get: { LoopbackSettings.directProbe },
                set: { LoopbackSettings.directProbe = $0; probeLoopback() }
            ))

            Button {
                probeLoopback()
            } label: {
                Label("重新探测", systemImage: "waveform.path.ecg")
            }
        } header: {
            Text("回环通道")
        } footer: {
            Text(loopbackFooter)
        }
    }

    private var loopbackText: String {
        switch loopbackProbe {
        case .reachable?: return "已连通"
        case .localNetworkDenied?: return "本地网络权限被拒"
        case .unreachable?: return "不通"
        case nil: return "未探测"
        }
    }

    private var loopbackFooter: String {
        var lines: [String] = [LoopbackSettings.provider.setupHint]
        if LoopbackSettings.directProbe {
            lines.append("直连开关是实验项：通了说明这版 iOS 允许 App 直连自己的 remoted，隧道 App 整条可以省掉；不通就是被拦，关掉它改用隧道。")
        }
        lines.append("启动 Runner 仍会撞系统密码弹窗：那是 iOS 的自动化授权密码，不是 App 密码，绕不过去。")
        lines.append("同刻只能挂一个 VPN：回环隧道和别的 VPN／DNS 拦截互斥，挂载前先断开。")
        return lines.joined(separator: "\n\n")
    }

    private func probeLoopback() {
        guard !loopbackChecking else { return }
        loopbackChecking = true
        Task { @MainActor in
            loopbackProbe = await LoopbackSettings.probe()
            loopbackChecking = false
        }
    }

    // MARK: - Swipt readiness

    private struct ReadinessItem: Identifiable {
        let id: String
        let ok: Bool
    }

    /// Four gates, in the order they fail in practice. The first two are what
    /// this app's own mount needs; Swipt additionally wants Wi-Fi, because its
    /// channel is bound to the LAN interface.
    private var readinessItems: [ReadinessItem] {
        [
            ReadinessItem(id: "Developer Disk Image 已挂载", ok: ddi.isMounted),
            ReadinessItem(id: "回环连通（\(LoopbackSettings.addressText)）", ok: loopbackProbe == .reachable),
            ReadinessItem(id: "Runner 在跑（127.0.0.1:8210）", ok: runner.isRunning),
            ReadinessItem(id: "当前是 Wi-Fi（Swipt 的通道只绑局域网接口）",
                          ok: NetworkTypeMonitor.shared.current == .wifi)
        ]
    }

    private var swiptSection: some View {
        Section {
            HStack {
                Text("Swipt 尚未接入")
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(readinessItems.allSatisfy(\.ok) ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(readinessItems.allSatisfy(\.ok) ? "前置齐全" : "缺前置")
                        .foregroundColor(.secondary)
                }
            }
            ForEach(readinessItems) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.ok ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(item.ok ? .green : .secondary)
                    Text(item.id).font(.footnote)
                    Spacer()
                }
            }
        } header: {
            Text("外部通道前置检查")
        } footer: {
            Text("这里只检查前置条件，不代表已经接入：掌舵目前没有接入 Swipt，也没有任何 Swipt 功能。前两项是掌舵自己挂载 DDI 就要满足的；后两项只有将来接 Swipt 才用得上。")
        }
    }

    /// What must be true before automation can run at all.
    ///
    /// The Developer Disk Image is the one hard prerequisite: without it the
    /// XCUITest runner dies in dyld before any of our code runs, so a missing
    /// DDI is not a degraded mode — it is the whole feature not working. This
    /// section states that, and offers the fix either way: mount it when it's
    /// absent, re-mount when it's there but the user has reason to redo it
    /// (a reboot drops it, and the status here can only report what it can see).
    private var requirementsSection: some View {
        Section {
            HStack {
                Text(L10n.t(.developerDiskImage))
                Spacer()
                HStack(spacing: 6) {
                    Circle()
                        .fill(ddi.isMounted ? .green : .orange)
                        .frame(width: 8, height: 8)
                    Text(ddi.summary)
                        .foregroundColor(.secondary)
                }
            }

            if let layout = ddi.layout {
                HStack {
                    Text(L10n.t(.mountPoint))
                    Spacer()
                    Text(layout.rawValue)
                        .font(.system(.body, design: .monospaced))
                        .foregroundColor(.secondary)
                }
            }

            // Offered in both states. Mounted is not the same as "nothing left
            // to do": the image is dropped by a reboot, and a stale or partial
            // mount looks identical from here, so re-mounting has to stay one
            // tap away rather than something you can only reach by rebooting.
            Button {
                showMountSheet = true
            } label: {
                Label(ddi.isMounted ? L10n.t(.remount) : L10n.t(.mountWithoutMac),
                      systemImage: ddi.isMounted ? "arrow.clockwise" : "externaldrive.badge.plus")
            }
        } header: {
            Text(L10n.t(.runtimeRequirements))
        } footer: {
            if ddi.isMounted {
                Text(L10n.t(.ddiReadyFooter))
            } else {
                Text(ddi.advice ?? "The Developer Disk Image isn't mounted, so the automation "
                                 + "runner can't launch.")
            }
        }
    }

    /// This device, read locally.
    ///
    /// Deliberately not sourced from the server's device_info: these values are
    /// available whether or not the runner is up, and they're most useful
    /// precisely when it isn't — "which iOS is this?" is the first question
    /// asked when the runner won't start.
    private var deviceSection: some View {
        Section {
            LabeledRow(L10n.t(.modelLabel), DeviceInfo.modelIdentifier)
            LabeledRow(L10n.t(.systemLabel), "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
            LabeledRow(L10n.t(.screenLabel), DeviceInfo.screenDescription)
            LabeledRow(L10n.t(.nameLabel), UIDevice.current.name, monospaced: false)
        } header: {
            Text(L10n.t(.deviceSection))
        }
    }

    /// Live state of the automation server.
    ///
    /// The server runs inside the XCUITest runner, a separate process, so this
    /// reports what an HTTP probe of it says rather than anything this app
    /// knows locally — the runner can be started or killed without the app
    /// being involved at all.
    private var serverSection: some View {
        Section {
            HStack {
                Text(L10n.t(.statusLabel))
                Spacer()
                switch runner.state {
                case .unknown, .checking:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(L10n.t(.checking)).foregroundColor(.secondary)
                    }
                case .running:
                    HStack(spacing: 6) {
                        Circle().fill(.green).frame(width: 8, height: 8)
                        Text(L10n.t(.running)).foregroundColor(.secondary)
                    }
                case .stopped:
                    HStack(spacing: 6) {
                        Circle().fill(.secondary).frame(width: 8, height: 8)
                        Text(L10n.t(.stopped)).foregroundColor(.secondary)
                    }
                }
            }

            HStack {
                Text(L10n.t(.addressLabel))
                Spacer()
                Text(verbatim: "127.0.0.1:\(appState.serverPort)")
                    .font(.system(.body, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            if case .running(let info) = runner.state {
                if let version = info.serverVersion {
                    HStack {
                        Text(L10n.t(.serverLabel))
                        Spacer()
                        Text(verbatim: version)
                            .font(.system(.body, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
                if let proto = info.protocolVersion {
                    HStack {
                        Text(L10n.t(.protocolLabel))
                        Spacer()
                        Text(verbatim: "v\(proto)")
                            .font(.system(.body, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
                if let methods = info.methodCount {
                    HStack {
                        Text(L10n.t(.methodsLabel))
                        Spacer()
                        Text(verbatim: "\(methods)")
                            .foregroundColor(.secondary)
                    }
                }
                if !info.capabilities.isEmpty {
                    NavigationLink {
                        CapabilityListView(capabilities: info.capabilities)
                    } label: {
                        HStack {
                            Text(L10n.t(.capabilitiesLabel))
                            Spacer()
                            Text(verbatim: "\(info.capabilities.count)")
                                .foregroundColor(.secondary)
                        }
                    }
                }
                if let visibility = runnerAdmin.visibility {
                    RunnerVisibilityRow(visibility: visibility)
                }
                if runnerAdmin.localNetworkDenied {
                    // Remote clients connecting in still work without it, so
                    // this is the only sign of why nearby discovery cannot.
                    Text(L10n.t(.runnerLocalNetworkDenied))
                        .font(.footnote)
                        .foregroundColor(.orange)
                }
                NavigationLink {
                    RunnerClientsView()
                } label: {
                    HStack {
                        Text(L10n.t(.authorizedClients))
                        Spacer()
                        if runnerAdmin.clientsLoaded {
                            Text(verbatim: "\(runnerAdmin.clients.count)")
                                .foregroundColor(.secondary)
                        }
                    }
                }
                // Count and visibility without opening the list, kept current
                // while this screen is shown (remote access and nearby can be
                // switched from the runner's notification at any time). Only
                // once paired: pairing itself is never started from here.
                .task(id: runnerAdmin.isPaired) {
                    while !Task.isCancelled && runnerAdmin.isPaired {
                        await runnerAdmin.loadClients()
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                    }
                }
                NavigationLink {
                    RunnerLogsView()
                } label: {
                    Text(L10n.t(.runnerLogs))
                }
                Button(role: .destructive) {
                    stopRunner()
                } label: {
                    Label(L10n.t(.stopServerButton), systemImage: "stop.fill")
                }
            } else {
                // Start lives here rather than in the toolbar: it belongs beside
                // the state it changes, and this is where the reason it might be
                // disabled is already on screen.
                Button {
                    startRunner()
                } label: {
                    Label(L10n.t(.startServer), systemImage: "play.fill")
                }
                .disabled(!ddi.isMounted)
            }
        } header: {
            Text(L10n.t(.serverSectionTitle))
        } footer: {
            if case .running = runner.state {
                Text("\(L10n.t(.addressLabel)): \(appState.serverPort) · \(L10n.t(.serverRunningFooter))")
            } else if !ddi.isMounted {
                Text(L10n.t(.mountFirstFooter))
            } else {
                Text(L10n.t(.startOpensRunnerFooter))
            }
        }
    }

    private func stopRunner() {
        // Paired with the runner: stop it over the encrypted channel.
        // Otherwise open its scheme, which (any app being able to open it)
        // only posts a confirmation on the device; the probe then settles the
        // displayed state.
        Task {
            if await runnerAdmin.stopRunner() {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await runner.check()
                return
            }
            await MainActor.run { openRunnerStopURL() }
        }
    }

    private func openRunnerStopURL() {
        UIApplication.shared.open(Self.runnerStopURL) { _ in
            Task {
                // Give the runner a moment to actually tear the listener down;
                // probing instantly would still see it up and flip back to
                // "Running" for one cycle.
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await runner.check()
            }
        }
    }

    private func startRunner() {
        launchFailed = false
        UIApplication.shared.open(Self.runnerURL) { ok in
            // The usual cause is the runner simply not being installed — the two
            // IPAs ship separately, so having this app is no guarantee.
            launchFailed = !ok
        }
    }
}

/// One numbered step in the "mount without a Mac" recovery flow.
private struct HelperRow: View {
    let index: Int
    let title: String
    let detail: String
    /// `nil` for a step the user performs here rather than in another app.
    let actionTitle: String?
    let url: URL?
    /// Opened when `url` uses a custom scheme and the app isn't installed.
    var fallbackURL: URL? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: "\(index)")
                .font(.caption.bold())
                .foregroundColor(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(.tint))

            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if let actionTitle, let url {
                Button(actionTitle) { open(url) }
                    .font(.caption.weight(.semibold))
                    // Rows sit in a List; .borderless keeps the tap on the button
                    // instead of letting the whole row swallow it.
                    .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 2)
    }

    private func open(_ url: URL) {
        UIApplication.shared.open(url) { ok in
            // A custom-scheme open fails when that app isn't installed; falling
            // back to its download page turns a dead tap into a way forward.
            guard !ok, let fallbackURL else { return }
            UIApplication.shared.open(fallbackURL)
        }
    }
}

/// The capability tags the running server advertises.
///
/// A flat list rather than a summary: these are what a client feature-detects
/// against, so the useful question is "is X there", which a searchable list
/// answers and a count does not.
private struct CapabilityListView: View {
    let capabilities: [String]

    var body: some View {
        List(capabilities.sorted(), id: \.self) { tag in
            HStack {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
                    .font(.caption)
                Text(verbatim: tag)
                    .font(.system(.body, design: .monospaced))
            }
        }
        .navigationTitle("Capabilities")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A right-aligned value row, the shape the rest of this screen already uses.
private struct LabeledRow: View {
    let label: String
    let value: String
    var monospaced = true

    init(_ label: String, _ value: String, monospaced: Bool = true) {
        self.label = label
        self.value = value
        self.monospaced = monospaced
    }

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(verbatim: value)
                .font(monospaced ? .system(.body, design: .monospaced) : .body)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

/// Facts about this device that don't need the server running.
enum DeviceInfo {
    /// e.g. "iPhone17,2". `UIDevice.model` only ever says "iPhone", which
    /// doesn't distinguish the hardware people actually care about here.
    static var modelIdentifier: String {
        // On the simulator `utsname.machine` reports the *host* architecture
        // ("arm64"), not a device model — the real identifier is passed in the
        // environment instead. Without this the row reads "arm64", which is
        // both wrong and confusing next to a real device's "iPhone17,2".
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return simulated
        }
        var sysinfo = utsname()
        uname(&sysinfo)
        let raw = withUnsafeBytes(of: &sysinfo.machine) { buf in
            buf.prefix { $0 != 0 }.map { UInt8($0) }
        }
        let id = String(decoding: raw, as: UTF8.self)
        return id.isEmpty ? UIDevice.current.model : id
    }

    /// Points and pixels — the two coordinate spaces the automation API mixes,
    /// so seeing both here saves a round trip when a screenshot looks wrong.
    static var screenDescription: String {
        let b = UIScreen.main.bounds
        let s = UIScreen.main.scale
        return "\(Int(b.width))×\(Int(b.height)) pt · \(Int(b.width * s))×\(Int(b.height * s)) px"
    }
}
