# NOTICE — 掌舵 (zhangduo) 私有构建 fork

本仓库是 **OpenMinis/iCTRL** 的私有构建 fork，仅用于本人设备上的个人研究与自用安装。

- 上游项目：https://github.com/OpenMinis/iCTRL
- 上游版本：`v1.98.26`（tag）
- 上游许可证：Apache License 2.0（见本仓库根目录 `LICENSE`、`NOTICE.md`，均**原样保留未改**）
- 本 fork 名称：**掌舵**，英文代号 `zhangduo`

## 与上游的关系

本 fork 与 OpenMinis 官方**没有任何关联、合作或背书关系**，不以 iCTRL 名义发布，也不代表上游立场。
Apache-2.0 允许修改与再分发，但要求保留许可证与声明、标注修改内容、不得暗示官方背书——本节即为此声明。

## 本 fork 相对 v1.98.26 的修改

只做「改名 + 增加一个探针 target + 增加 CI workflow」，不改动自动化引擎的运行逻辑。

### 1. 工程与产物改名

| 项 | 上游 | 本 fork |
| --- | --- | --- |
| Xcode project / scheme | `iCTRL` | `zhangduo` |
| 主程序 target / 产物 | `iCTRL.app` / `iCTRL.ipa` | `zhangduo.app` / `zhangduo.ipa` |
| UI 测试 target | `iCTRLUITests` | `zhangduoUITests` |
| Runner 产物 | `iCTRLUITests-Runner.app/.ipa` | `zhangduoUITests-Runner.app/.ipa` |
| 主程序 Bundle ID | `com.openminis.ictrl` | `com.deathryu.zhangduo` |
| Runner Bundle ID | `com.openminis.ictrl.uitests.xctrunner` | `com.deathryu.zhangduo.uitests.xctrunner` |
| 探针 Bundle ID | （无） | `com.deathryu.zhangduo.probe` |
| 显示名 | iCTRL | 掌舵（Runner 显示 `Zhangduo Runner`） |

改名目的：与手机上已安装的官方 iCTRL（`com.openminis.ictrl`）共存，互不覆盖。

### 2. 功能标识符改名（避免与官方安装串台）

- URL scheme：`ictrl` → `zhangduo`，`ictrl-app` → `zhangduo-app`
- Bonjour 服务类型：`_ictrl._tcp` → `_zhangduo._tcp`
- Keychain service：`com.openminis.ictrl.auth` → `com.deathryu.zhangduo.auth`
- GCD queue label、日志文件名前缀、UTI 等内部标识：`com.openminis.ictrl.*` → `com.deathryu.zhangduo.*`
- 构建设置变量：`ICTRL_BUNDLE_PREFIX` → `ZHANGDUO_BUNDLE_PREFIX`（`Config/Signing.xcconfig`、`Scripts/setup-signing.sh`、`Makefile`）

### 3. 新增 `BrightnessProbe` target

A1-full（写 `UIScreen.main.brightness` + `wantsSoftwareDimming` 后的回弹判定、自绘遮罩 overlay 断言）与 A3-full（`isIdleTimerDisabled` 常亮）测试用探针 App。
源码 `zhangduoProbe/BrightnessProbe.swift`，只使用公开 API，无私有调用、无网络、无权限申请。上游无此 target。

### 4. 新增 CI workflow

`.github/workflows/build-unsigned-ipa.yml`：在 GitHub 托管的 macOS runner 上构建无签名 / ad-hoc 签名的三份 IPA，并校验三份 IPA 内 `CFBundleIdentifier` 不含 `com.openminis` 前缀（防与官方包冲突）。上游无 CI 配置。

### 5. 未改动的内容

- `iCTRLApp/`、`iCTRLKit/`、`iCTRLUITests/` 的目录名与 Swift 业务逻辑（含自动化引擎、RPC 协议、DDI 挂载流程）保持上游原样；仅按上表做字符串级标识符替换。
- `LICENSE`、`NOTICE.md` 原样保留。
- 第三方依赖（idevice, MIT）版本与拉取方式不变。

## 使用范围

个人自用：仅安装在本人的 iOS 设备上，不对外分发、不商业使用、不用于任何违法用途；不涉及越狱、不解密第三方 App、不绕过 FairPlay、不采集他人数据。
