import SwiftUI

/// The console: the panels M1 asked for, plus the one-button end-to-end run.
///
/// Layout follows where each control actually lives, not the menu order:
/// brightness and keep-awake are host-side (A1/A3), so they act immediately on
/// this app; everything that needs XCTest goes through the runner and therefore
/// needs a paired client first. The section headers say which is which so a
/// greyed-out button is never a mystery.
struct ConsoleView: View {
    @AppStorage("runnerPort") private var runnerPort: Int = 8210

    @StateObject private var caps = DeviceCapabilities()
    @StateObject private var flow = ConsoleFlow()
    @StateObject private var status = RunnerStatus(port: 8210)
    @StateObject private var direct = DirectPortProbe()

    @State private var client: RunnerClient?
    @State private var paired = false
    @State private var busy = false
    @State private var banner: String?
    @State private var clipboardText: String?

    // Read tuning. Same keys ZD.ReadConfig.load() reads, so a change here is
    // live on the next run — no rebuild, no reinstall.
    @AppStorage("read_bundle_id") private var readBundleId = "com.apple.springboard"
    @AppStorage("read_max_depth") private var readMaxDepth = 12
    @AppStorage("read_max_elements") private var readMaxElements = 400
    @AppStorage("read_max_children") private var readMaxChildren = 0
    @AppStorage("read_min_nodes") private var readMinNodes = 12
    @AppStorage("read_attempts") private var readAttempts = 2
    @AppStorage("read_settle_ms") private var readSettleMs = 500
    @AppStorage("read_retry_ms") private var readRetryMs = 1200
    @AppStorage("read_visible_only") private var readVisibleOnly = false
    @AppStorage("read_skip_probes") private var readSkipProbes = true
    @AppStorage("read_dump_source") private var readDumpSource = false
    @AppStorage("read_bounded") private var readBounded = true
    @AppStorage("read_probe_ax") private var readProbeAX = false
    @AppStorage("read_icon_offset") private var readIconOffset = 45.0

    var body: some View {
        Form {
            if let bannerText = banner {
                Section {
                    Text(bannerText)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            runnerSection
            channelSection
            brightnessSection
            awakeSection
            clipboardSection
            flowSection
            readTuningSection
        }
        .navigationTitle("掌舵控制台")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: activate)
        .onDisappear(perform: deactivate)
        // Brightness is written by the system too (auto-brightness, app
        // switches), so poll it while the console is up instead of trusting one
        // read at appear time.
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            caps.refresh()
        }
    }

    // MARK: - Runner

    private var runnerSection: some View {
        Section {
            HStack(spacing: 8) {
                Circle()
                    .fill(status.isRunning ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(runnerStateText)
                    .font(.footnote)
                Spacer()
                Button(paired ? "已配对" : "配对") {
                    Task { await pair() }
                }
                .buttonStyle(.bordered)
                .disabled(busy || paired)
            }

            HStack {
                Text("端口")
                    .font(.footnote)
                Spacer()
                Text("127.0.0.1:\(runnerPort)")
                    .font(.footnote.monospacedDigit())
                    .foregroundColor(.secondary)
            }

            if paired {
                Button("忘记凭证") {
                    client?.forget()
                    client = RunnerClient(port: runnerPort)
                    paired = false
                    banner = "本机凭证已清除，需要时重新配对。"
                }
                .font(.footnote)
                .foregroundColor(.red)
            }
        } header: {
            Text("Runner（自动化后端）")
        } footer: {
            Text("配对由 Runner 发出通知，长按允许即完成；凭证存 Keychain，只在本机使用。")
        }
    }

    private var runnerStateText: String {
        switch status.state {
        case .unknown:
            return "状态未知，正在探测"
        case .checking:
            return "探测中"
        case .running(let info):
            var bits = ["运行中"]
            if let version = info.serverVersion { bits.append("v\(version)") }
            if let count = info.methodCount { bits.append("\(count) 个方法") }
            return bits.joined(separator: " · ")
        case .stopped:
            return "未运行（先在设置页「启动 Runner」）"
        }
    }

    // MARK: - Channel A (49152 direct)

    private var channelSection: some View {
        Section {
            HStack {
                Text("判定")
                Spacer()
                Text(direct.verdict.label)
                    .font(.footnote)
                    .foregroundColor(direct.verdict == .untested ? .secondary : .primary)
            }

            Button {
                Task { await direct.run() }
            } label: {
                HStack(spacing: 8) {
                    if direct.running { ProgressView() }
                    Text(direct.running ? "探测中…" : "测 127.0.0.1:49152")
                }
            }
            .disabled(direct.running)

            ForEach(direct.lines, id: \.self) { line in
                Text(line)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("通道 A · 49152 直连")
        } footer: {
            Text("只证明端口是否在听、iOS 放不放行回环；RSD 握手属于 M2，不在这里假装测过。隧道地址那一行是对照，两条路都不通才说明服务没起。")
        }
    }

    // MARK: - Brightness

    private var brightnessSection: some View {
        Section {
            HStack {
                Text("当前亮度")
                Spacer()
                Text(DeviceCapabilities.fmt(caps.brightness))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }

            Slider(
                value: Binding(
                    get: { caps.brightness },
                    set: { value in _ = caps.setBrightness(value, softwareDimming: false) }
                ),
                in: 0...1
            )

            HStack(spacing: 8) {
                ForEach([0.0, 0.05, 0.3, 0.6, 1.0], id: \.self) { value in
                    Button(DeviceCapabilities.fmt(value)) {
                        _ = caps.setBrightness(value)
                    }
                    .buttonStyle(.bordered)
                }
            }

            Button("记下当前亮度并压到最暗") {
                _ = caps.setBrightness(0.05)
            }
            .buttonStyle(.borderedProminent)

            Button("恢复到运行前亮度") {
                _ = caps.restoreBrightness()
            }
        } header: {
            Text("亮度 · 本机执行")
        } footer: {
            Text("写的是系统亮度，切到别的 App 也保持；低于面板下限会饱和到 0，回读与请求不一致属正常（A1 结论）。")
        }
    }

    // MARK: - Keep awake / overlay

    private var awakeSection: some View {
        Section {
            Toggle(
                "阻止自动锁屏",
                isOn: Binding(
                    get: { caps.keepAwake },
                    set: { value in _ = caps.setKeepAwake(value) }
                )
            )

            HStack {
                Text("自绘遮罩")
                Spacer()
                Text(DeviceCapabilities.fmt(caps.overlayAlpha))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }

            Slider(
                value: Binding(
                    get: { caps.overlayAlpha },
                    set: { value in _ = caps.setOverlay(alpha: value) }
                ),
                in: 0...0.8
            )

            Button("关闭遮罩") {
                _ = caps.setOverlay(alpha: 0)
            }
            .disabled(caps.overlayAlpha == 0)
        } header: {
            Text("常亮与遮罩 · 本机执行")
        } footer: {
            Text("常亮只在本 App 前台期间生效。遮罩是本 App 自绘的黑色窗口，点按可穿透；XCUITest 自己那条「Automation Running」横条在系统层，盖不住。")
        }
    }

    // MARK: - Pasteboard

    private var clipboardSection: some View {
        Section {
            Button("读取本机剪贴板") {
                let result = caps.readPasteboard()
                clipboardText = result.text
                banner = result.note
            }
            if let text = clipboardText, !text.isEmpty {
                Text(text)
                    .font(.footnote)
                    .lineLimit(4)
            }
        } header: {
            Text("剪贴板")
        } footer: {
            Text("从本进程读，iOS 可能弹一次「允许粘贴」；Runner 侧同名能力留给通道 A。")
        }
    }

    // MARK: - Read tuning

    /// These are ordinary request parameters. Six builds were spent guessing
    /// them one at a time — child cap, depth, retry count, waits, which probes
    /// run — and every guess cost a CI run plus three reinstalls. Adjustable
    /// here, they cost one tap.
    private var readTuningSection: some View {
        Section {
            DisclosureGroup("读屏调参") {
                HStack {
                    Text("bundle_id")
                    Spacer()
                    TextField("com.apple.springboard", text: $readBundleId)
                        .multilineTextAlignment(.trailing)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .font(.footnote.monospaced())
                }
                Stepper("max_depth：\(readMaxDepth)", value: $readMaxDepth, in: 4...40)
                Stepper("max_elements：\(readMaxElements)", value: $readMaxElements, in: 100...4000, step: 100)
                Stepper("max_children：\(readMaxChildren == 0 ? "自动" : String(readMaxChildren))",
                        value: $readMaxChildren, in: 0...2000, step: 50)
                Stepper("节点下限，低于则重取：\(readMinNodes)", value: $readMinNodes, in: 0...60)
                Stepper("最多读几次：\(readAttempts)", value: $readAttempts, in: 1...4)
                Stepper("读前等待：\(readSettleMs) ms", value: $readSettleMs, in: 0...3000, step: 100)
                Stepper("重试等待：\(readRetryMs) ms", value: $readRetryMs, in: 0...5000, step: 100)
                Toggle("bounded 取树", isOn: $readBounded)
                Toggle("读屏自检（探目标与图标查询）", isOn: $readProbeAX)
                HStack {
                    Text("图标在文字上方")
                    Spacer()
                    TextField("pt", value: $readIconOffset, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                }
                Toggle("只读屏幕内（visible_only）", isOn: $readVisibleOnly)
                Toggle("跳过 scroll_position / keyboard 探测", isOn: $readSkipProbes)
                Toggle("结果里附读屏原文（前 600 字）", isOn: $readDumpSource)
            }
        } footer: {
            Text("直接进 page_source 请求，改完点「跑一遍端到端」就生效，不用重装。max_children 填 0 表示交给 Runner 自己定（SpringBoard 用 50；1.0.6 试过 800，私有接口返回的是一棵只剩 4 个节点的树）。关掉 bounded 就走全量快照那条路：慢，但和 bounded 是两条独立通道，主屏读不全时可以拿它做对照。打开「读屏自检」会在读完之后再探一次目标本身：是否存在、状态、窗口数、图标查询能拿到几个、各自叫什么。主屏的无障碍树是空壳（只有 Application/Window/Other，没有名字），所以主屏一律改用 OCR 读屏；点 OCR 到的文字时自动上移「图标在文字上方」这个距离，落到图标本体上。")
        }
    }

    // MARK: - End-to-end

    private var flowSection: some View {
        Section {
            HStack {
                Text("目标标签")
                Spacer()
                TextField("留空＝自动", text: $flow.targetLabel)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 150)
                // Typing appends to whatever is there; without a clear button the
                // only way to retarget was to select-all by hand.
                if !flow.targetLabel.isEmpty {
                    Button {
                        flow.targetLabel = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Text("压暗到")
                Slider(value: $flow.dimLevel, in: 0...1)
                Text(DeviceCapabilities.fmt(flow.dimLevel))
                    .font(.footnote.monospacedDigit())
                    .foregroundColor(.secondary)
            }

            Button {
                Task { await runFlow() }
            } label: {
                HStack(spacing: 8) {
                    if flow.running {
                        ProgressView()
                    }
                    Text(flow.running ? "运行中…" : "跑一遍端到端")
                }
            }
            .disabled(flow.running || !paired)

            if !flow.steps.isEmpty {
                ForEach(flow.steps) { step in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: step.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundColor(step.ok ? .green : .red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(step.phase.rawValue) · \(step.backend.rawValue) · \(step.ms) ms")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(step.detail)
                                .font(.footnote)
                        }
                    }
                }
            }
        } header: {
            Text("端到端 · \(flow.summary)")
        } footer: {
            Text("回主屏 → 压暗 → 读屏 → 定位 → 点击 → 常亮 → 恢复。第一步由 Runner 按 Home 回主屏：读屏读的是前台 App，人在本页面点按钮时前台就是它自己。目标标签填主屏图标名（「设置」「相机」这类），不是 App 内的标题；留空则由程序挑一个——优先设置、相机、照片这类，跳过删除、卸载之类。主屏停在 App 资源库页或文件夹里也能跑：那次读屏节点太少会自动再回一次主屏重读。恢复步无条件执行，中途失败也会把亮度与常亮还原。")
        }
    }

    // MARK: - Actions

    private func activate() {
        status.startPolling(every: 3)
        caps.refresh()
        let existing = RunnerClient(port: runnerPort)
        client = existing
        paired = existing.isPaired
    }

    private func deactivate() {
        status.stopPolling()
        _ = caps.setOverlay(alpha: 0)
        caps.tearDownOverlay()
    }

    private func pair() async {
        busy = true
        defer { busy = false }

        let candidate = RunnerClient(port: runnerPort)
        do {
            try await candidate.pair()
            client = candidate
            paired = true
            banner = "配对完成。手机上那条通知就是这次授权，凭证已存 Keychain。"
        } catch {
            banner = ZD.describe(error)
        }
    }

    private func runFlow() async {
        guard let current = client else {
            banner = "先配对，再跑流程。"
            return
        }
        // The run starts from the home screen: page_source reads the frontmost
        // app's tree, and the default target (the Settings icon) only exists there.
        await flow.run(client: current, caps: caps)
        if let error = flow.lastError {
            banner = error
        } else {
            banner = "端到端跑完：\(flow.summary)。"
        }
    }
}
