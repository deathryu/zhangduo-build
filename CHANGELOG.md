## 1.0.47（48）

**这一版修「卡在 keypad 阶段、61 秒才收尾」。**

### 根因：不是找不到键，是每次属性读取都要走一趟往返

1.0.46 直接调 `unlock_now`：日志停在 `unlock stage: keypad`，RPC 40 秒超时返回空，
到 61 秒才收尾（`unlock_now 61075ms`），locked 仍为 true。人眼看到上滑成功、
密码键盘弹出，之后没有任何动作，过一会儿黑屏。

问题不在命名匹配，而在查询方式。`keys` / `buttons` / `descendants` 返回的是「元素绑定」，
读每个元素的 `label` / `identifier` / `value` 各是一次往返；SpringBoard 的树又大，
几百个元素叠起来就是几千次往返，一分钟的时间全花在这里——后面
`usedBeforeTyping > 4.6` 的预算保护根本执行不到。

### 改：一次快照 + 纯本地遍历 + 坐标点按

- `keypadSnapshot()`：一次 `snapshot()` 把整棵树取回来，在本地递归找数字键，
  记下每个键的屏幕坐标（`frame` 中点）、节点数、屏上有字元素的摘要（最多 24 条）。
  快照抛的是 `NSException`，`try?` 接不住，走 `ForegroundApp.safeSnapshot`。
- 数字键一律按坐标点：`FastActionHandler.tapSequence` 合成连点，1.2 秒没解锁就回退
  `tapPoints` 逐点 `coordinate.tap()`。不再把键「查回来」再点。
- 上滑最多两次，且额外压一道时间闸：累计超过 4 秒就带着诊断返回，不让调用方等到超时。
- 日志多两行：`unlock stage` 区域新增 `snapshot <ms>ms nodes=<n> keys=<k>`，下次一眼能看出快照本身慢不慢。

### 回归点

- 直接 `unlock_now`：应看到 `snapshot` 行与 `unlock stage: type`，`elapsed_ms` 明显小于 6 秒。
- 仍失败时看 `snapshot_ms` / `tree_nodes` / `screen_digest`：0 节点是快照读不到（可见性问题），
  有节点但没数字是键名不同（命名问题）。
- 密码红线不变：只进 Keychain 与内存，不回显、不进日志/elements/page_source/错误消息；
  连续失败 2 次即停；字母数字键盘报 `unsupported_keyboard`。

## 1.0.46（47）

**这一版修「键盘明明弹出来了，却说没有键盘」。**

### 修：数字键根本不在 `buttons` 里

1.0.45 返回 `no_keypad`、`swipes: 2`、7.7~8.6 秒，但人眼看见密码键盘已经弹出来了。
原因是查询只看了 `springboard.buttons`，而锁屏密码键盘的数字键落在 `XCUIElementTypeKey`，
`buttons` 一个都匹配不到。

现在按代价递增分三轮找：`keys` + `buttons` 按 label 精确匹配 → 两类全量遍历并同时认
label / identifier / value（`keypad-1` 这种写法也认）→ 最后不限类型全扫一遍。
只有全都没凑齐才报 `no_keypad`。

### 修：查询次数固定，不再把时间耗在轮询上

旧代码每轮 `waitFor` 里反复查询整棵树，两轮就把 7.7~8.6 秒花完，人眼看着键盘弹出来
又自己收回去（然后屏幕熄了）。现在改成滑一次、等一次、查一次，最多两次。

### 加：失败时能看见树长什么样

- `no_keypad` 返回新增 `tree_nodes`：SpringBoard 树里有几个节点。为 0 说明快照没覆盖
  锁屏键盘（是「读不到」而不是「键名对不上」），两种修法完全不同。
- 同时返回 `screen_digest`：屏上有字元素的 label / identifier / value / y，最多 24 条。
- 新增 `running_late` 结果：找键盘花掉 4.6 秒以上就不按键了，直接告诉你「没来得及打」，
  而不是等成一个 TIMEOUT。

### 加：别让屏幕熄掉

- 滑动期间屏幕若自己熄了就补点亮一次（黑着屏上滑不生效）。
- 失败返回前若屏幕是黑的，点亮一次：密码界面无人输入会被系统收起，屏幕跟着熄，
  下一次连「手机亮着」这个前提都不成立。
- 键盘出现但手机其实已被 Face ID 或人解开时，返回 `unlocked` 而不是 `no_keypad`。

## 1.0.45（46）

**这一版修 `unlock_now` 一调就报 `Must be called on the main thread`。**

### 修：`unlock_now` 不在主线程名单里

XCTest 的 UI 调用要在主线程做。`iCTRLUITests` 里有一张 `mainThreadMethods` 名单，命中就把整个方法搬到主线程：
`tap`、`page`、`lock`、`unlock` 都在里面，**`unlock_now` 漏了**——从 `unlock` 里转调时它在主线程，直接调用时却在后台线程，第一个 XCUITest 调用就撞断言。

- `mainThreadMethods` 补 `unlock_now`。
- 连带修 `relock_after_s`：延迟回锁原来在后台队列直接按电源键，同样要主线程，改为显式跳回主线程。

### 改：把按键压进调用方的 6 秒超时

`unlock_now` 整段在主线程跑，慢一点就会撞客户端 6 秒超时（1.0.43 的 `elements` 就是这样）。
逐位 `key.tap()` 每位一次 testmanagerd 往返，6 位就是 6 次，占掉大半预算。

- 密码键改为一次坐标合成连点（`FastActionHandler.tapSequence`），一个事件记录排完 6 下，少 5 次往返。
- 合成连点没有回执：等 1.2 秒看锁屏有没有解除，没解除就回退逐个元素点按，行为与旧版一致。
- 唤醒等待 0.45→0.35 秒，位间隔 0.12→0.10 秒，解锁等待 4.0→2.5 秒（成功即返回，只影响失败时的等待）。
- 服务端预算 `extendedTimeoutMethods` 补 `unlock_now`（6→15 秒），避免超时后堵住后续调用。

### 加：阶段日志与 `key_mode`

失败时不再是黑盒，`logs` 里能看到走到哪一步：

```
🔓 unlock stage: wake / keypad / type / wait-unlock
```

返回体新增 `key_mode`：`sequence`（合成连点成功）或 `element`（回退逐个点按）。

## 1.0.44（45）

**这一版做的是「手机常态锁着」这件事：锁着的时候，工具得知道自己锁着。**

用法定了：手机平时保持锁屏，只有要测 App 的时候才解锁。此前这条路是断的——Runner 在手机已经锁着的时候被拉起来，它却当成手机是亮的。

### 修：Runner 在锁屏状态下启动，认不出自己锁着

根子在 `LockStateMonitor` 只挂了 `com.apple.springboard.lockstate` 的通知，而通知只在状态「变化」那一刻回调一次。Runner 常常是在手机已经锁着之后才起来的，那次变化早发生过了，回调不会再补一遍，`_isLocked` 就一直停在初值 `NO`：锁着的手机被当成亮着的，读屏读不到东西、点击点不中，最后报出来的是「元素不存在」这种看不出真相的错——然后调用方去查选择器，越查越偏。

- 注册通知成功后立刻 `notify_get_state` 主动问一次，把初值对齐到真实状态，并写一条启动日志（`lock state at startup = locked/unlocked`）。
- 新增 `refreshLockState`：随时可以主动再问一次，用于「刚做完一个会改变锁屏状态的动作、又想立刻拿到确定答案」的地方。

### 新增：锁屏时动作类方法直接说 `device_locked`

锁着的时候点、划、输、开 App 全都打在锁屏界面上，什么也做不成，但报出来的是「元素不存在」「点不到」。现在 `dispatch` 进门先看锁屏状态，命中就直接返回：

```
-32001 device_locked: the phone is on the lock screen, so tap has nothing to act on.
        Call unlock first (set_unlock_password once beforehand); unlock_status says
        whether a password is stored and how many attempts are left.
```

`data` 里带 `reason: device_locked`、`recovery: unlock`、`locked: true`，一眼看得出该干什么。

拦的是动作类：`tap` / `double_tap` / `long_press` / `swipe` / `page*` / `scroll_*` / `type*` / `clear_text` / `drag` / `gesture` / `find_and_tap` / `press` / `launch_app` / `activate_app` / `terminate_app` / `screen_text` / `ocr` / `set_autolock` / `set_idle_timer` / `pasteboard_get` / `wait_change`。

**读类故意不拦**（`elements` / `page_source` / `screenshot`）——锁屏界面本身也能读，有些检查恰恰是要看它。锁屏相关的方法（`unlock` / `lock` / `is_locked`）更不能拦，否则就没有出路了。

### 修：`unlock` 以前只按两下 HOME，其实没解开

旧的 `unlock` 只按 HOME 把屏点亮：手机上设了密码就停在锁屏界面，而它照样返回成功。调用方以为解开了，接着的每一步都打在锁屏界面上。

现在 `unlock` 和 `unlock_now` 走同一条路：

- 已经没锁 → `Screen already unlocked`，`attempted: false`、`succeeded: true`。
- 锁着且有密码 → 真解（点亮 → 上滑 → 找键盘 → 输密码 → 确认锁屏解除）。
- 锁着但没存密码 → 退回原来的唤醒行为，并明确 `reason: no_password`、`recovery: set_unlock_password`、`succeeded: false`，不再假装成功。

### 新增：`unlock_status` 带亮度与前台

锁着其实有两种、处理方式不同：屏是黑的（要先点亮）和屏亮着停在锁屏界面（直接上滑输密码）。以前调用方要另外问一次 `get_brightness` 才知道面对的是哪一种，现在一次带出：

- `screen_luma`（0~1）与 `screen_black`（`luma < 0.06`），只在锁屏时读，不锁就不截这张图。
- `foreground`：现在前台是谁。

### 新增：`unlock_now` 可带 `restore_app` 与 `relock_after_s`（都可选）

解锁完停在主屏，调用方接下来要操作的那个 App 已经不在了；再补一次 `launch_app` 常常在锁屏刚解除时抢不到前台。

- `restore_app: "<bundle_id>"`：解成功后把这个 App 拉回前台，返回 `restored` 与 `foreground`。
- `relock_after_s: <秒>`（上限 3600）：解成功这么多秒后自动锁回去，返回 `relock_after_s`。**默认不锁**——解锁的时候人可能正拿着手机在用，自动回锁只能是显式要的。

### 修：`is_locked` 拿的是确切答案

这个方法就是用来要一个确切值的，不该拿一个可能还没被通知刷新的旧缓存回答。现在它主动 `refreshLockState`，并顺手带出 `has_password`——调用方能一次判断「锁着，且我有没有本事解开」。

### 没变的红线

- 密码只进 Keychain（after first unlock、this device only）与内存各一份，不回显、不进日志 / `page_source` / `elements` / 错误消息。
- 连续失败 2 次即停。
- 点亮屏幕只在亮度低时才按电源键（同一颗键，亮着按就熄了）。
- Face ID / Touch ID 不绕；重启后首次解锁不尝试；字母数字键盘报 `unsupported_keyboard`。

## 1.0.43（44）

**这一版只做一件事：把「6 秒超时」的根子拔掉——快路径写好了却一直排在整树快照后面，等于没写。**

### 修：elements / chat_anchors 的 6 秒超时

上一版给 `elements` 加了长列表快路径，实测仍是 6.1 秒，而且返回里没有 `read_mode` / `read_ms`。这两个字段只在快路径命中时才写；它们不出现，说明快路径根本没跑到。

根子在 `elements` 进门第一件事：先做一次 `XCUIApplication(bundleIdentifier:).snapshot()`，也就是把整棵树读一遍，然后才轮到快路径。复杂页面（聊天页、设置页）单这一次快照就要 6 秒以上，客户端的 6 秒超时在那一行就断了，后面写得再快也没机会执行。

- `elements`：整树 `snapshot()` 挪到快路径之后，只有快路径没接住才付这份代价。
- `elements`：快路径的第二档（限深度 + 只渲染可见区）不再要求「必须截断」才用。页面小、没截断，那就是完整答案，没有理由为了等一个截断标记再去读整棵树。
- `elements`：解析出节点但全被过滤（纯文本页 / 全在屏外）时直接回空结果，不再退回整树——那只会把一个快的空答案换成一个慢的空答案。
- `pageRead`：新增浅读优先分支，只给聊天类读法（`chat_anchors`、`chat_messages`）开。走的还是 visibleListBody 那条不走 snapshot 的路，接不住才回落整树。
- 页面缓存窗口 700ms → 2500ms。一轮里 `page_signature` → `page_diff` → `chat_anchors` 问的是同一屏，700ms 常常刚好过期，于是同一棵树被读了三次。

返回里现在应该能看见 `read_mode`（`visible_list` / `bounded` / `bounded_full`）和 `read_ms`。

### 修：set_autolock 撞上「设置停在子页」

上次失败在 `stuck at: open 显示与亮度 — no 显示与亮度 row on the Settings home screen`：设置 App 会记住上次停在哪一页，验收时留在了「开发者模式」，下次进去就找不到只有根页才有的那一行。

- 新增回根页预处理：进去先看有没有「显示与亮度」，没有就点左上返回，最多五次，每点一次重新确认。
- 根页那个位置是「编辑」不是「返回」，点它只会弹菜单，所以认出来就直接停，不在那儿空转。
- 还是回不去就明确报 `Settings is still on a sub-page`，并把当时屏上的文字一起带回来。

### 不变

`unlock_status` / `set_unlock_password` / `clear_unlock_password` / `unlock_now`、`script.save` 的 schema、`script.schema`、`script.run` 的参数校验，行为与 1.0.42 完全一致。

### 已知仍会慢

`page_source` 走的还是整树读——它的语义就是「整棵树」，浅读会给一个不完整的答案。acceptance 脚本里如果主要是拿 `page_source` 循环，还是会慢；改用 `elements` 或 `chat_anchors`，或者依赖 2.5 秒缓存。

## 1.0.42（43）

**这一版四件事：让 Runner 自己会解锁、让脚本自己会声明参数、把 set_autolock 的主线程报错修掉、让 elements 在大页面上不再等满 6 秒。**

### 新：自动解锁（Runner 内做，不依赖其它 App）
四个方法，密码只存 Keychain（独立 service）与内存各一份：

- `set_unlock_password {"password":"123456"}`：收 4 到 12 位数字；只回 `{stored, backend, digits}`。密码本身不回显，不出现于日志 / config / page_source / elements / 错误消息。
- `unlock_status`：只读——存没存、还能试几次、是否已锁死、上次结果。
- `unlock_now`：亮度低于阈值才按电源键点亮（亮屏时按会熄屏，所以先判亮度）→ 上滑找密码键盘 → 逐位点数字 → 等 4 秒确认锁屏消失。**必返 `attempted` / `succeeded` / `reason`**，「没开始」和「试了但没进去」能分清。
- `clear_unlock_password`：Keychain、内存、失败计数一起清。

红线照旧：连续失败 2 次即停（不把设备自己的锁定次数耗光）；Face ID / Touch ID 不绕；重启后首次解锁不尝试，返回提示而不是撞墙；字母数字混合密码返回 `unsupported_keyboard` 而不是乱点。`unlock_now` 单独给 40 秒 RPC 预算——亮屏加最多两次上滑、最多 12 位、再等 4 秒确认，6 秒会在流程中间把 RPC 掐断。

### 新：action 模型（脚本能声明参数，声明了就在执行前被校验）
- `script.save` 多了 `input_schema` / `output_schema`（JSON 对象或 JSON 文本），落在 `<name>.schema.json` 侧车；脚本正文保持纯 JS，改契约不用重写脚本。
- `script.schema {"name":"..."}`：一次拿到 `input_schema`、`input_params`、`input_required`、**能直接拿去跑的 `args_example`**、`output_schema` 与 `enforced`。
- `script.run` 在脚本启动前按契约校验：缺必填项、类型不对、enum 不匹配、超出范围直接拒（-32602，点名哪个字段），声明的 `default` 自动填上并回显 `defaults_applied`。**没声明 schema 的脚本行为完全不变。**
- `budget_ms` 是 `timeout_ms` 的同义词，两者都给取更紧的那个；脚本里可用 `zd.emit(v)` 攒中间结果（返回 `events[]`）、`zd.remaining_ms()` 看剩余预算、`zd.cancelled()` 判断是否已到点。
- `script.list` 每行带 `input_params` / `input_required`；`script.schema` 进脚本黑名单，脚本不能自己调自己。

校验器只支持 JSON Schema 的一个子集（object / properties / required / type / enum / default / minimum / maximum / minLength / maxLength），不认的键当没写。校验器自己变成第二个 bug 来源时，「参数不靠猜」省下的时间会被它的误报全吃回去。

### 修：`set_autolock` 不再报主线程错
跨 App 那四步原先在错误的队列上跑，返回主线程错误；已挪回主线程执行，并单独给 30 秒预算。

### 修：`elements` 长页面不再等满 6 秒
页面很长时 `elements` 会走整树快照并撞 6 秒超时；现在走快路径，长页面也能在预算内返回。

### 撤销：空闲自动退出
`idle_exit_s` 整块拆除，Runner 常驻、手动退。本版不含任何空闲自动退出逻辑。

# 更新记录

## 1.0.41（42）

**这一版的主题：把「动作打滑、点到键盘上、读页面太慢」这三件烦人事分别收口，另外让读页面能只读一块。**

### 新：quiet 模式（少截图、不判定）
每个动作后本来都要跑一次 `settle` 判定（`ScreenSettle` 每 250ms 采一帧、36×78 网格比对，一次动作 3~5 帧）。新增配置键 `quiet`（boolean，默认 `false`），`config.set {"key":"quiet","value":true}` 打开后，动作前 baseline 采样、动作后 `settle` 等待、`hit_warning`、`alertWatch` 一并跳过，`settle` 字段不再出现在返回里。动作本身一行不改；`cmd.settle:false` 老行为不变；`blind` 模式和 `launch_app` 等首屏采样保留。净效果：每次动作少 3~5 帧截图。

### 新：区域 OCR（只识别一块）
`screen_text` 支持 `region:"x,y,w,h"`（屏幕点，逗号空格分号都认）。识别前按屏幕点→像素比例裁剪再交给 Vision，框外的东西自然不出现；坐标仍按整屏返回，`tap` 直接吃 `center_x`/`center_y`。返回新增 `ocr_region` 回显实际生效区域，没传 `region` 时该字段不出现。小于 8×8 或完全出屏就退回整屏、不报错。取舍：框得越小越快，但孤立短文本识别率会下降。

### 撤：空闲自动退出（原计划本版新增，已取消）
原打算让 Runner 静默 120 秒就自己停，好让系统那条「Automation Running」黑层平时不挂着。实测该黑层是 XCUITest 自己画的系统级覆盖，任何 App 窗口都盖不住，让 Runner 自己退出换不来干净屏幕，只换来每次都要重新 `zhangduo://start`。**本版把整套 `idle_exit_s` 拆掉**（`JSONRPCServer.onRequest` 回调、`lastActivityAt`、2 秒 `safetyTimer` 里的 `enforceIdleExit`、`idle_exit_s` 配置键及 `config.get`/`config.set` 文档），**Runner 保持常驻，不会自己退**；要长期用手机时手动退出 Runner 即可。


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
