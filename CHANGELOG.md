# 更新记录

## 1.0.41（42）

**这一版的主题：把「动作打滑、点到键盘上、横条一直挂着」这三件烦人事分别收口，另外让读页面能只读一块。**

### 新：quiet 模式（少截图、不判定）
每个动作后本来都要跑一次 `settle` 判定（`ScreenSettle` 每 250ms 采一帧、36×78 网格比对，一次动作 3~5 帧）。新增配置键 `quiet`（boolean，默认 `false`），`config.set {"key":"quiet","value":true}` 打开后，动作前 baseline 采样、动作后 `settle` 等待、`hit_warning`、`alertWatch` 一并跳过，`settle` 字段不再出现在返回里。动作本身一行不改；`cmd.settle:false` 老行为不变；`blind` 模式和 `launch_app` 等首屏采样保留。净效果：每次动作少 3~5 帧截图。

### 新：区域 OCR（只识别一块）
`screen_text` 支持 `region:"x,y,w,h"`（屏幕点，逗号空格分号都认）。识别前按屏幕点→像素比例裁剪再交给 Vision，框外的东西自然不出现；坐标仍按整屏返回，`tap` 直接吃 `center_x`/`center_y`。返回新增 `ocr_region` 回显实际生效区域，没传 `region` 时该字段不出现。小于 8×8 或完全出屏就退回整屏、不报错。取舍：框得越小越快，但孤立短文本识别率会下降。

### 新：空闲自动退出（横条平时不挂着）
`JSONRPCServer` 新增 `onRequest` 回调，`handleConnection` 入口触发——任何 HTTP 请求都算一次活动（`/rpc`、`/quick`、`/logs`、`/schema` 全算）。复用已有的 2 秒 `safetyTimer` 查 `idle_exit_s`（int 0~3600，**默认 120 秒**），静默到点 `keepRunning = false`，日志写 `💤 idle Ns ≥ 120s — stopping the runner`，XCTest 会话结束、系统那条「Automation Running」横条随之消失。
- 有请求在跑不会误退（单个 RPC 预算上限 30 秒）。
- **退出后不会自动拉起**，下次要重新走一次 `zhangduo://start`（自愈留到下一版）。
- 不想用：`config.set {"key":"idle_exit_s","value":0}` 回到常驻；想更激进：`value=60`，实际 2 秒一查。

### 修：滑动护栏可清零
以前同一页连做几次无效滑动后会被护栏锁死。新增 `habitResetMethods`（`elements`/`page_source`/`page_diff`/`page_signature`/`find_element`/`find_and_tap`/`tap`/`type`/`wait_change`/`scroll_until_stable`），成功即清零并写日志 `✅ [method] cleared N ...`；拒绝文案重写成「前几次页面完全没变」+ 两条可执行修法（读页面按 ref 动手，或 `force:true`）。

### 修：elements 不再返回屏外元素
`visible_only` 判据从「frame 有交集」改成「中心点在屏内」，屏高 874 上 `y=885` 的节点不再列出；新增 `offscreen_skipped`/`offscreen_hint`、`unlabeled_skipped`/`unlabeled_hint`；新增 `nav_bar` 字段单独捞导航栏按钮（最多 6 条，不占 `items` 的 60 条额度，返回按钮以上一屏标题作 label）。全仓面向 AI 的文案里 `scroll_to_element` 清零。

### 修：键盘遮挡不再硬点
点输入框后键盘升起会把按钮顶到键盘下，`isHittable` 常仍报 `true`，之前一律放行，触摸实际落在键盘键上。现在改用几何判定：元素中心 `midY > 键盘上沿 + 4` 即拒绝（`covers_from_y` 含中文候选栏约 45pt 修正），拒绝文案给两条修法——先收键盘再重读 `elements`，或键盘在时重读用当时的 ref；`force:true` 可跳过。`elements` 侧同步扣掉键盘覆盖区，被挡的节点改为计数 `keyboard_covered_skipped` + `keyboard_covered_hint`。
- 副作用：`tap` by ref 每次多一次键盘探测（capped shallow snapshot，有 `isSlowTree`/`justLaunched` 保护）。
- **不做**：不阻止键盘弹出——`becomeFirstResponder` 是目标 App 内部行为，XCUITest 拦不住。

### 新：真常亮（B 方案）
新增 `set_autolock` 与 `GET /quick?action=autolock&value=never`：走 设置→显示与亮度→自动锁定，四步导航后回读确认，`applied` 只有回读值与请求匹配才为 `true`；失败回 `applied:false` + 卡住的 `stage` 与当时屏上文字。`restore_app` 默认 `true`，只碰「自动锁定」这一个开关，总预算 26 秒。取值 `never/off/永不`、`30s`、`1min`、`2min`、`3min`、`4min`、`5min`。

### 怎么验
1. 护栏：连做 4 次无效滑动被拒 → `elements` 读一次、`tap` 一个 ref、再滑动应成功，日志见 `✅ ... cleared`。
2. 屏外过滤：设置首页 `elements` 不应出现中心在屏外的节点，返回按钮在 `nav_bar`。
3. 常亮：`/quick?action=autolock&value=never` 回 `applied:true`、`after`「永不」；`value=2min` 可还原。
4. 键盘遮挡：打完字键盘竖起时 `elements` 不列被盖住的按钮、带 `keyboard_covered_skipped`；旧 ref `tap` 报 `can't be tapped: the on-screen keyboard covers it ...`。
5. quiet：开 `quiet` 后动作返回无 `settle`，关掉后 `settle` 回来。
6. 区域 OCR：`screen_text {"region":"0,300,393,200"}` 带 `ocr_region`，`y` 落在 300~500，直接 `tap` 能点到；非法值退回整屏。
7. 空闲退出：`idle_exit_s=60` 后静默一分钟，日志 `💤 idle ...`、横条消失、RPC 连不上（预期），`zhangduo://start` 恢复。

---

## 1.0.37（38）

**这一版的主题：App 里那两页真的能用了，慢读默认不再慢。**

### 修：脚本清单页打错了端口
`/scripts` 只存在于 Runner（8210）——清单是 Runner 扫自己的脚本目录得出的。主 App 的 8201 上同一个路径没有实现，只会回 `runner_not_ready`，所以那一页永远是「Runner 还没准备好」。现在这两页都直连 `127.0.0.1:<runnerPort>`（默认 8210），不依赖主 App 服务起没起。

### 修：使用说明页改成三档来源
Runner 实时（8210）→ 主 App 实时（8201）→ 包内 `Manual.md` 离线版。顶部注明正文来自哪一档；两个端口互相独立，8201 没启动不影响从 Runner 取，8210 没启动也能从主 App 取到实时版。文案不再把 8201 叫 Runner。

### 修：慢读四项
- `page_signature` 的 `icons` 默认改为 **false**：签名、锚点、各段耗时照旧返回，无字图标与未命名控件要显式 `icons:true` 才做（省一次截图、每个候选一次绘制）。
- `page_signature` 纳入 15 秒预算（原 6 秒），长列表页不再被当成超时丢掉。
- 慢读排队时明确回 **BUSY** 并点名占住通道的那次读；这类调用保证没有执行，可以安全重试，不再套用动作通道「卡住的点击」那套措辞。

## 1.0.36（37）

**这一版的主题：让人和 AI 都能自己查明白，而不是靠问人。**

### 新增：内置中文说明书
- `GET /manual` —— 整篇中文说明书，**免鉴权、只读、不含任何设备信息 / token / 日志**。
  - `?format=html` 网页版（App 内直接打开）
  - `?format=json` 机器索引：版本、分组、每个方法的中文摘要与示例、端点表、配置键、错误码
  - `?section=<slug>` 只取一节，`?method=<name>` 只取一个方法
- `GET /help` → 302 到 `/manual`，少记一个路径。
- 新 RPC 方法 `help`：加密通道里也能问同一份内容，`help{"section":"workflows"}` / `help{"method":"tap"}`。
- App 内新增「使用说明」页：优先用 WKWebView 读本机端点的网页版（内容永远和实现同源），Runner 没在跑时回退到包内离线文本。入口两处：主界面导航栏的书本图标、设置页一条。
- `GET /skill` 顶部加了一行中文指路，英文原版保持不动。

### 新增：文档不再手抄
- 说明书由「方法注册表 + 中文摘要表 + 运行时真实白名单 + 打包的叙事正文」四份东西拼出来，同一个生成器产出 Markdown / HTML / JSON 三种格式。加一个方法不会出现"文档没写"；删一个参数不会出现"文档还写着"。
- `/quick` 的动作表原来存在两份（分发的 switch 和 help 的字典），现在抽成 `QuickActionSpec` 单一来源：不在表里的 action 一律 400，文档里也不可能出现表里没有的动作。

### 升级注意
- 说明书是只读的，不碰任何既有行为；不设 `quick_token` 也不影响 `/manual`。
- 本版同时包含脚本双路线与 Scripts 清单页（见下）。

---

## 1.0.35（36）

### 新增：`/quick` 快捷指令 HTTP 入口
- `GET http://127.0.0.1:8210/quick`，**仅 loopback、`cors:false`**，浏览器页面读不到，只有快捷指令 / 本机程序能打。
- 动作：`help` `dim` `bright` `idle` `status` `script`。前五个免鉴权，`script` 要 `quick_token`。
- 一个按钮把屏幕调暗、开常亮、查状态，不需要写任何客户端代码。
- 并发只有一条道：上一个动作没跑完，第二个得到 `429` + `Retry-After: 1`；`status` 例外，永远不占道。
- 幂等动作 0.7 秒内重复请求直接回放上次结果，快捷指令连点两下不会执行两次。

### 升级注意
- token 只能通过加密通道设：`config.set{"key":"quick_token","value":"..."}`，规则 4~128 字符、不能含 `& # ? =`。
- 首次打 `127.0.0.1` 时系统会弹「允许连接」，只弹一次，点允许。

---

## 1.0.34

### 新增：图标记忆的视觉指纹
- 无字图标除了位置和几何特征，再记一份 64 位视觉指纹。
- 匹配改成**双判**：几何先筛，指纹再确认。位置相近但图标换了的，不再误命中。

---

## 1.0.32 / 1.0.33

构建与分发基线版本：三包（主 App / Runner / 探针）统一版本号、自建分发源就位、真机验收通过。功能上的改动已经并入后续版本，这里不再单列。
