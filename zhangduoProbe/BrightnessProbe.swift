//
//  BrightnessProbe.swift
//  A1-full + A3-full 探针 App
//
//  只做两件事：
//   1) A1：写 brightness(+wantsSoftwareDimming) 后切到别的 App 前台 30 秒，后台持续回读，判断是否被系统回弹
//   2) A3：宿主自身在前台时开 isIdleTimerDisabled，跑 10 分钟，判断是否真的不锁屏
//
//  全部公开 API，无私有调用、无网络、无权限申请。编译方式见同目录 project.yml。
//

import SwiftUI
import UIKit

// MARK: - 采样点

struct Sample: Identifiable {
    let id = UUID()
    let t: Double            // 相对开始秒数
    let readback: Double     // 回读到的 brightness
    let foreground: Bool     // 采样时本 App 是否前台
}

// MARK: - 探针

@MainActor
final class Probe: ObservableObject {

    // A1
    @Published var samples: [Sample] = []
    @Published var a1Running = false
    @Published var target: Double = 0.05
    @Published var useDimming = true
    @Published var a1Report = ""
    @Published var liveBrightness: Double = -1

    // A3
    @Published var keepAwake = false
    @Published var a3Remain: Int = 0
    @Published var a3Report = ""

    @Published var log: [String] = []

    private var a1Timer: Timer?
    private var a3Timer: Timer?
    private var startAt = Date()
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private let sampleInterval: Double = 1.0   // 1 秒一次，共 30 次
    private let sampleCount = 30

    var screen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first
    }

    private var csvURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("a1_samples.csv")
    }

    func note(_ s: String) {
        let t = String(format: "%.1f", Date().timeIntervalSince(startAt))
        log.append("[\(t)s] \(s)")
    }

    // MARK: 写亮度（与方案中 set_brightness + set_software_dimming 同一组 API）

    func applyTarget() {
        guard let s = screen else { note("拿不到 UIScreen"); return }
        s.wantsSoftwareDimming = useDimming
        s.brightness = CGFloat(target)
        liveBrightness = Double(s.brightness)
        note("写入 brightness=\(String(format: "%.2f", target)) softwareDimming=\(useDimming) 回读=\(String(format: "%.3f", liveBrightness))")
    }

    func restoreBrightness(_ v: Double) {
        guard let s = screen else { return }
        s.brightness = CGFloat(v)
        s.wantsSoftwareDimming = false
        note("恢复 brightness=\(String(format: "%.2f", v)) softwareDimming=false")
    }

    // MARK: A1

    func startA1() {
        guard !a1Running else { return }
        samples.removeAll()
        a1Report = ""
        startAt = Date()
        try? FileManager.default.removeItem(at: csvURL)
        a1Running = true

        applyTarget()

        // 让 App 在后台还能跑 30 秒
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "a1-sampling") { [weak self] in
            Task { @MainActor in
                self?.note("后台任务到期，系统将挂起")
                self?.endBgTask()
            }
        }

        a1Timer = Timer.scheduledTimer(withTimeInterval: sampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        if let t = a1Timer { RunLoop.main.add(t, forMode: .common) }

        // 2 秒后自动尝试拉起 Fish Pocket，失败就提示手动切
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            Task { @MainActor in
                let candidates = ["dsh://", "fishpocket://"]
                var opened = false
                for scheme in candidates {
                    if let url = URL(string: scheme), UIApplication.shared.canOpenURL(url) {
                        UIApplication.shared.open(url)
                        self.note("已尝试打开 \(scheme)")
                        opened = true
                        break
                    }
                }
                if !opened {
                    self.note("两个 scheme 都打不开，请手动切到 Fish Pocket（com.wsw.dsh-ios）")
                }
            }
        }
    }

    private func tick() {
        guard let s = screen else { return }
        let fg = UIApplication.shared.applicationState == .active
        let sample = Sample(t: Date().timeIntervalSince(startAt), readback: Double(s.brightness), foreground: fg)
        samples.append(sample)
        liveBrightness = sample.readback
        appendCSV(sample)

        if samples.count >= sampleCount { finishA1() }
    }

    private func appendCSV(_ s: Sample) {
        let line = String(format: "%.2f,%.4f,%d\n", s.t, s.readback, s.foreground ? 1 : 0)
        if let h = try? FileHandle(forWritingTo: csvURL) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? ("t,readback,foreground\n" + line).write(to: csvURL, atomically: true, encoding: .utf8)
        }
    }

    private func finishA1() {
        a1Timer?.invalidate(); a1Timer = nil
        a1Running = false
        endBgTask()

        let values = samples.map(\.readback)
        guard let mn = values.min(), let mx = values.max() else { a1Report = "无采样"; return }
        let drift = abs(Double(mn) - target)
        let bgCount = samples.filter { !$0.foreground }.count
        let pass = (mx - mn) <= 0.02 && drift <= 0.02

        a1Report = """
        采样 \(samples.count) 点（其中后台 \(bgCount) 点）
        目标 \(String(format: "%.2f", target))　最低 \(String(format: "%.3f", mn))　最高 \(String(format: "%.3f", mx))
        最大波动 \(String(format: "%.3f", mx - mn))　与目标偏差 \(String(format: "%.3f", drift))
        判定：\(pass ? "通过 —— 写完切走 30 秒不回弹（A1 成立）" : "不通过 —— 亮度被系统或环境改写，需看 CSV 定位时刻")

        备注：若后台采样点为 0，说明 App 一进后台就被挂起，本机拿不到后台读数；此时以「肉眼 30 秒不变亮」为准，并把结果记为"肉眼通过 / 数据不可用"。
        """
        note("A1 结束")
    }

    func openFishPocket() {
        for scheme in ["dsh://", "fishpocket://"] {
            if let url = URL(string: scheme), UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url); note("手动按钮打开 \(scheme)"); return
            }
        }
        note("scheme 均不可用，请从后台程序切过去")
    }

    func exportCSV() {
        note("CSV 路径：\(csvURL.path)")
        UIPasteboard.general.string = csvURL.path
    }

    // MARK: A3（宿主前台常亮）

    func startA3() {
        keepAwake = true
        UIApplication.shared.isIdleTimerDisabled = true
        startAt = Date()
        a3Remain = 600
        a3Report = "运行中：请保持本 App 前台、不要碰屏幕"
        note("isIdleTimerDisabled = true")
        a3Timer?.invalidate()
        a3Timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.a3Tick() }
        }
    }

    private func a3Tick() {
        a3Remain -= 1
        if a3Remain <= 0 { finishA3() }
    }

    private func finishA3() {
        a3Timer?.invalidate(); a3Timer = nil
        keepAwake = false
        UIApplication.shared.isIdleTimerDisabled = false
        a3Report = "若 10 分钟内屏幕一直亮着 → 通过（宿主前台常亮有效）；若中途自动锁屏 → 不通过，说明该 App 已不在前台活跃"
        note("A3 结束，isIdleTimerDisabled = false")
    }

    func stopA3Early() {
        a3Remain = 0
        a3Timer?.invalidate(); a3Timer = nil
        keepAwake = false
        UIApplication.shared.isIdleTimerDisabled = false
        a3Report = "已手动停止（未跑满 10 分钟，结果不可作为判据）"
    }

    private func endBgTask() {
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }
    }
}

// MARK: - UI

struct ContentView: View {
    @StateObject private var probe = Probe()
    @State private var showLog = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {

                    Group {
                        Text("A1　写亮度后切走是否保持").font(.headline)
                        HStack {
                            Text("目标亮度 \(String(format: "%.2f", probe.target))")
                            Slider(value: $probe.target, in: 0...1, step: 0.01)
                        }
                        Toggle("wantsSoftwareDimming（压得更低）", isOn: $probe.useDimming)
                        HStack {
                            Button("只写一次（不测）") { probe.applyTarget() }
                            Button("开始 A1 测试") { probe.startA1() }.disabled(probe.a1Running)
                            Button("切 Fish Pocket") { probe.openFishPocket() }
                        }
                        Text("当前回读：\(probe.liveBrightness < 0 ? "—" : String(format: "%.3f", probe.liveBrightness))")
                            .font(.system(.footnote, design: .monospaced))
                        if !probe.a1Report.isEmpty {
                            Text(probe.a1Report).font(.system(.footnote, design: .monospaced))
                        }
                        Button("复制 CSV 路径") { probe.exportCSV() }
                    }

                    Divider()

                    Group {
                        Text("A3　宿主前台常亮 10 分钟").font(.headline)
                        HStack {
                            Button("开始常亮测试") { probe.startA3() }.disabled(probe.keepAwake)
                            Button("提前停止") { probe.stopA3Early() }
                        }
                        Text(probe.a3Remain > 0 ? "剩余 \(probe.a3Remain) 秒" : "未运行")
                        if !probe.a3Report.isEmpty {
                            Text(probe.a3Report).font(.footnote)
                        }
                    }

                    Divider()

                    Button(showLog ? "收起动作日志" : "展开动作日志") { showLog.toggle() }
                    if showLog {
                        ForEach(Array(probe.log.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.system(.caption, design: .monospaced))
                        }
                    }

                    Spacer(minLength: 40)
                }
                .padding()
            }
            .navigationTitle("亮度 / 常亮探针")
            .onAppear { probe.applyTarget() }
        }
    }
}

@main
struct BrightnessProbeApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}