# M1 落地说明：控制台骨架 / 通道 B 设备控制 / 端到端一条流程

日期：2026-12-28
前置：M0 v2 通过（`output/M0_20261228/M0实测结论_v2_20261228.md`），通道 B 手机侧全链路已验证。

本次按老马拍板的三件事落地，逐项说明改了哪个文件、判据是什么、还差什么。

---

## 一、宿主 Console 骨架

新增目录 `iCTRLApp/M1/`，四个文件，加一个入口。

| 文件 | 职责 |
| --- | --- |
| `M1/RPCContract.swift` | RPC 契约层：方法名/参数名常量、`ZD.Outcome` 结果类型、错误中文化、`page_source` 结果的最小遍历（定位/计数） |
| `M1/DeviceCapabilities.swift` | 宿主侧真实生效的设备能力：亮度、常亮、自绘遮罩、剪贴板 |
| `M1/ConsoleFlow.swift` | 端到端六步流程与逐步计时/记录 |
| `M1/ConsoleView.swift` | SwiftUI 控制台面板（Runner 状态与配对、亮度、常亮与遮罩、剪贴板、端到端） |
| `Views/MainView.swift` | 左上角加控制台入口（`gauge.with.dots.needle.bottom.50percent`），设置页不动 |

设计取舍（都是 M0 实测倒推的，不是猜的）：

- **能力按「谁在前台」分家**。亮度与常亮写在宿主 App 里，直接生效（A1 / A3 已验证）；凡是需要 XCTest 的（读屏、点击、截图、`home`）走 Runner RPC。面板分区标题直接写明「本机执行」还是需要配对，避免出现灰按钮却不知道为什么灰。
- **亮度判据是回读与上一次比，不是与请求比**。`set_brightness` / `setBrightness` 都返回 `previous` 与回读值；低于面板下限时 iOS 会饱和到 0，回读对不上请求是正常的（A1 结论）。
- **常亮只在宿主前台有效**。Runner 永远不是前台进程，`set_idle_timer` 在 Runner 侧因此返回 `foreground_effective: false`，注释与 `/schema` 描述里都写明「别依赖它」，把真话摆在前面。
- **遮罩是自绘的，盖不住系统横条**。`set_overlay(alpha: 0...0.8)` 用 `windowLevel = .alert + 1` 的穿透窗口，点按可穿透；iOS 自己那条「Automation Running」在 XCUITest 层，任何 App 窗口都盖不住 —— 这正是 A2 要问的问题，别混淆。
- **凭证只存 Keychain**。沿用 `RunnerClient`：配对走 `/pair` 的 X25519，key 与 token 存 `KeychainStore(account: "runner-admin")`，`forget()` 抹掉。401 自动 forget 并提示重新配对。

## 二、通道 B 落地

fork 改名与许可已在前序 commit 完成：项目/ scheme `zhangduo`、UI 测试 target `zhangduoUITests`（产物 `zhangduoUITests-Runner.app`）、bundle id `com.deathryu.zhangduo*`、URL scheme `zhangduo` / `zhangduo-app`；`LICENSE`、`NOTICE_FORK.md` 保留并标注修改，不暗示上游背书。

本轮补的三个 RPC 方法（原 iCTRL v1.98.26 只有剪贴板读取的零散用法，没有对外方法）：

| 方法 | 参数 | 返回 |
| --- | --- | --- |
| `set_brightness` | `brightness` 0...1（必填） | `brightness, requested, previous, read_back_matches_request, note` |
| `get_brightness` | — | `brightness` |
| `set_idle_timer` | `disabled` bool（必填） | `is_idle_timer_disabled, requested, process, foreground_effective, note` |
| `pasteboard_get` | — | `text, length, has_strings, change_count, note?` |

三处改动保证契约自洽（少一处就是运行时 `-32601`）：

1. `iCTRLUITests/ActionCommand.swift`：新增 `brightness: Double?`、`idleDisabled: Bool?` 解析（`params["brightness"]` / `params["disabled"]`）。
2. `iCTRLUITests/ActionHandler.swift`：`dispatchInner` 加 4 个 case；`knownMethods` 同步登记（「Did you mean」依赖它）；实现放在 `// MARK: - Device controls`，用 `onMain` 把 UIKit 调用搬回主线程（RPC 到达在后台线程），写后 `usleep(150ms)` 让面板斜坡走完再回读。
3. `iCTRLKit/RPCMethod.swift`：`RPCMethodRegistry.methods` 注册 4 个 `RPCMethodDef`，`GET /schema` 自动带出。

已跑通的旧方法（`device_info`、`page_source`、`tap`、`home`、`screenshot`、`/pair`、`/whoami`）名字全部收敛进 `ZD.Method`，写错就是编译错误，不会变成运行时错误码。

## 三、端到端一条流程

`ConsoleFlow.run(client:caps:)`，顺序与判据：

| 步 | 执行者 | 动作 | 通过判据 |
| --- | --- | --- | --- |
| 1 压暗 | 宿主 | `setBrightness(dimLevel)`，默认 0.05 | 回读显著低于初始值（或饱和到 0） |
| 2 读屏 | Runner | `page_source`（`max_depth=24`, `max_elements=400`，超时 20s） | 返回可遍历树，统计节点数 |
| 3 定位 | 本地 | 遍历树找 `label/name/text/value` 含目标标签、且有坐标的节点 | 命中并给出中心点 |
| 4 点击 | Runner | `tap{x,y}` | 返回成功，并报告 `settle.stable` |
| 5 常亮 | 宿主 | `setKeepAwake(true)` | 回读 `isIdleTimerDisabled == true` |
| 6 恢复 | 宿主 | `restoreBrightness()` + `setKeepAwake(false)`，**无条件执行** | 亮度回到运行前值，常亮关闭 |

两条硬规矩写在代码注释里：恢复步无论前面哪步失败都跑（留一台半暗+常亮的手机会比失败本身更麻烦）；每一步都记录，包括没跑起来的（只显示「跑到哪」的日志解释不了「为什么停」）。

默认目标标签是「设置」，因为流程从主屏开始 —— `page_source` 读的是最前台 App 的树，主屏才有「设置」图标。换目标时在面板里改「目标标签」即可。

## 四、边界与未完成

- **控制中心「启动 Runner」控件**：需要新建 Widget Extension target（`WidgetKit` + `ControlWidget`，iOS 18+），牵动 `project.yml`、签名与安装包结构，按老马意见排在 M1 末或 M1.5，本轮未做。
- **A2（灰罩归属）**：仍待老马回话 —— 读树点 Back 时屏幕上有没有「Automation Running」横条。有 = 通道 B 自带横条（预期，遮罩盖不住）；没有 + 49152 三条过 = 通道 A 可用。
- **49152 直连**：探针已进控制台（见第六节），M1 内就能出第一条结论；RSD 握手仍属 M2，不阻塞 M1。
- **Runner 侧 `set_idle_timer` 不是前台能力**：只对自己进程有效，真常亮必须宿主 App 在前台。这是 M0/A3 的结论，不是实现缺陷。

## 五、验证方式

Xcode 侧无签名构建（`build-unsigned-ipa.yml`）产出三包；安装后按此顺序验收：

1. 掌舵 → 设置页「启动 Runner」→ 手机通知「🟢 掌舵 服务已就绪 / 运行于 127.0.0.1:8210(仅本机)」。
2. 掌舵 → 左上角仪表盘进控制台 → Runner 行显示「运行中 · vX · N 个方法」，N 应为原方法数 + 4。
3. 点「配对」→ 手机长按允许 → 显示「已配对」。
4. 亮度区拖 Slider：屏幕即时变化，回读跟随；「记下当前亮度并压到最暗」后切到别的 App，屏幕仍暗（A1 复证）。
5. 主屏状态下点「跑一遍端到端」：六行逐步全绿，结束后屏幕亮度回到动手前的值。
6. `curl -s http://127.0.0.1:8210/schema`（或经掌舵）确认 4 个新方法在列。
7. 控制台「通道 A · 49152 直连」点「测 127.0.0.1:49152」：先看回环判定，再看隧道对照行。

## 六、49152 直连探针（通道 A 第一层）

`iCTRLApp/M1/DirectPortProbe.swift`，控制台第二分区，只回答一个问题：本机 App 能不能连上自己设备上的 `127.0.0.1:49152`。

四档判定：

| 判定 | 含义 | 对 M2 的含义 |
| --- | --- | --- |
| 49152 在听 | 连上并收到字节 | 回环放行，值得投 RSD 握手 |
| 连上但无回话 | TCP 通、对端不主动说话 | 需握手才能定性，不当作失败 |
| 连不上 | 拒绝 / 超时 / 本地网络被拒 | 通道 A 在本机不可行，全押 B |
| 未测 | 没点过 | — |

同时跑 `10.7.0.1:49152` 作对照：隧道通、回环不通 = 限制在 iOS loopback 权限，不是服务没起；两条都不通 = 服务根本没跑起来。

边界写死在 UI footer 与代码注释里：探针只证明"端口在听、iOS 放不放行"，不假装测过 RSD 握手。握手要真做，得按 `RemoteServiceDiscovery` 的帧格式实现客户端，那是 M2 的事。
