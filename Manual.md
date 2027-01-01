# 掌舵 · 中文说明书

版本 {{VERSION}} · 本文随包内置，也会在 App 里直接打开。

这台设备（iPhone）上跑着一个叫「掌舵 Runner」的进程：它把 `com.deeplink` 之外的整套 iOS 自动化能力——读屏、点击、输入、截图、跑脚本——收在一个 HTTP 服务后面。谁连上 127.0.0.1 的这个端口，谁就能操作这台手机。

读者有两类，用同一份文档：
- **人**：看每节的中文说明和示例，照着手动配快捷指令、排障。
- **AI**：跳到第 3、4、5 节拿机器可读的清单，或者直接 `GET /manual?format=json`。

分节清单（`?section=` 可用值）：{{SECTIONS}}

---

## airules | 0. AI 使用须知（红线）

**先读这一节，再看别的。** 下面六条是硬约束，不是建议：违反了会拿到 `warning`，连续违反会拿到 `refused`——那时要显式传 `force:true` 才放行。

| 编号 | 红线 | 换成什么 |
| --- | --- | --- |
| R1 | 动手之前先读结构，禁止用截图或 OCR 代替定位 | `elements{"interactive_only":true}` / `page_source{"visible_only":true}` |
| R2 | OCR 只做兜底：同一页 `find_element` 明确 not found 之后才用 `screen_text`，用完立刻回到元素树 | `elements` → `tap{"ref":"el_12"}` |
| R3 | 禁止盲拖：滑动前说清在找什么，滑完用 `page_signature` / `page_diff` 验证；连续两次没变化必须停（服务端也会记：连续 3 次没动，下一次手势直接拒绝，`force:true` 放行） | `page_diff` |
| R4 | 长列表一次到底，用 `scroll_until_stable`，不许边滚边读 | `scroll_until_stable{"max_scrolls":6}` |
| R5 | 定位只用 `ref`，不抄 frame / 坐标去点 | `tap{"ref":"..."}` |
| R6 | 要点的东西树里没有：先 `elements` 或 `page_source` 全量再判断，不要直接上 OCR | `elements{"interactive_only":false}` |

**每个方法都有两句话跟着数据走**：`GET /manual?format=json` 里每个方法条目带 `avoid_when`（什么情况下别用它）和 `prefer`（该用什么）；顶层 `ai_rules` 是上面这六条，`rules_version` 是它们的版本。

**三条会当场纠正你**（不读文档也会撞上）：

- `screen_text` 返回时，如果元素树里已经有这些字：结果带 `prefer:"element"`、命中元素的 `prefer_ref` 和 `warning`，写明下次该怎么拿 ref。
- `swipe` / `drag` / `page` 前后页面完全没动：结果带 `no_effect:true`，别再拖，重新读页面。
- 同一会话里反复无效（`screen_text` 连续 3 次、滑动连续 3 次没动）：先是 `warning`，再继续就是 `refused`，要 `force:true` 才放行。

**让正确做法变便宜的那条**：`elements` 只回 `ref / type / label / frame`，默认 `visible_only` + `interactive_only` + `max:60`，1–2k 字符——比 OCR 便宜，比 `page_source` 小一个数量级，而且给的是能反复用的 ref。要定位就用它。

---

## overview | 1. 这是什么

一句话：**把 iPhone 的操作暴露成一个本机 API。**

它不越狱，不解密，不抓包。用的是 Apple 自己的 XCUITest 无障碍通道（`AXUIElement` + 合成事件），所以能做的和系统"辅助功能"能做的边界一致，做不到的（改写别的 App、读别人沙盒、开关 Wi-Fi）就是做不到。

三层的分工：
1. **Runner**（本进程，`com.deathryu.zhangduo.uitests.xctrunner`）：唯一真正碰手机的一层，拥有无障碍、合成手势、截屏、剪贴板。
2. **掌舵 App**（`com.deathryu.zhangduo`）：看板。看连接、看日志、看说明、配参数，不执行操作。
3. **调用方**：电脑上的脚本 / 快捷指令 / 任何能发 HTTP 的东西。它只说"点那个按钮"，从不算坐标。

```
调用方  ──HTTP(127.0.0.1:8210)──▶  Runner  ──AX+XCTest──▶  iOS
   ▲                                  │
   └──── /schema /skill /manual ◀─────┘   （只读的说明书，不需要钥匙）
```

为什么不直接让电脑算坐标：iOS 的坐标是点（point），同一台机器的屏幕坐标系会随画中画/悬浮窗/旋转变化。`device_info` 给的 `points_per_pixel` 和 screen 尺寸才是准的，让 Runner 自己换算，调用方永远只谈元素。

---

## quickstart | 2. 五分钟上手

**第一步：确认它在跑。**
浏览器（就在这台手机上）打开 `http://127.0.0.1:8210/whoami`，看到 `device_id` 和版本号就说明活着。

**第二步：拿到"钥匙"（加密信封）。**
除了 `/schema` `/skill` `/manual` `/quick`（分级）`/whoami`，其余都要走 `/rpc`，而 `/rpc` 只认加密信封。首次用 `POST /pair`，设备上会出现确认，允许后拿到配方，之后每个请求包一层 v1 信封。Python 客户端已经把这一层封好了：

```
GET  http://127.0.0.1:8210/skill/clients/python   # 拿到 ictrl_rpc.py
python ictrl_rpc.py call device_info
```

**第三步：先读，再动。**
```
device_info            # 屏幕多大、当前前台是哪个 App、坐标系怎么算
page_source            # 现在屏幕上有什么（元素、label、frame）
find_and_tap{"element_id":"发送"}   # 找到"发送"并点它
```

**第四步（可选）：一句话触发。**
快捷指令里放一个"获取 URL 内容"，指向
`http://127.0.0.1:8210/quick?action=dim`
就能用一个按钮把屏幕调暗。非要跑脚本才需要 token，其余动作免。

**最容易踩的三个坑**
1. 拿 `screenshot` 当"看看屏幕"的手段——一张图几十万字符，上下文一次就废了。要看结构用 `page_source`，要看文字用 `screen_text`，只有树里和 OCR 都没有（纯图形）才截图。
2. `tap` 传坐标。坐标会因为悬浮窗偏移，正确做法是 `find_element` 拿 ref 再点。
3. 收到 `TIMEOUT` 就重发。动作其实已经落地了，重发等于点两次。先 `logs` 看 `⏱ ✓ <方法>` 再决定。

---

## endpoints | 3. 端点全表

{{ENDPOINTS}}

**鉴权三档**
- **免**：只读、无隐私（`/schema` `/skill` `/docs` `/manual` `/help` `/whoami`）。设计上就是为了在"还没配对"或"钥匙丢了"的时候也能拿到文档。
- **分级**：`/quick`。只有 loopback，`cors:false`，页面读不到；动作里只有 `script` 要 token。
- **加密信封 / 一次性票**：`/rpc` 要信封；`/logs*` 要 `stream_ticket` 换来的票（60 秒、一次性）。

---

## quick | 4. /quick 快捷指令全表

入口：`GET http://127.0.0.1:8210/quick`，**只接受来自 127.0.0.1 的连接**（`isLoopback` 硬判），且不返回任何 CORS 头——所以浏览器页面里的 JS 读不到它，只有快捷指令、本机 App、本机脚本能打。

{{QUICK}}

**共同规则**
- `action` 缺省等于 `help`，返回上表的机器版（`ok`、`actions`、`examples`、`manual` 字段）。
- **并发只有一条道**：上一个动作没跑完时，第二个动作直接 `429` + `Retry-After: 1`。例外是 `status`——它永远不占道，因为它正是"别的动作卡住时"要调的东西。
- **幂等动作有 0.7 秒回放窗口**：同一动作同一参数在 0.7 秒内重复请求，直接返回上次的结果（日志记 `→ quick <action> replayed`）。快捷指令连点两下不会真的执行两次。
- 走的还是 `/rpc` 那条 `onRPCRequest` 通道，所以队列、6 秒看门狗、日志、计时全都一致；`/quick` 不是第二条执行路径。
- 例外是 `set_autolock`：它要跨 App 走系统设置页，Runner 侧预算放宽到 30 秒（其余方法仍是 6 秒），期间占着那条道，`status` 照常可查。
- 同一个参数里出现 `&` `=` `#` 或中文，必须百分号编码。

**`script` 动作的两步准备**
1. 先在加密通道里设口令：`config.set{"key":"quick_token","value":"ma2026qd"}`
   - 规则：4~128 字符，不能含 `&` `#` `?` `=`（它们会破坏 URL 参数）。
2. 之后 URL 带上同一个值：`?action=script&name=acceptance&token=ma2026qd`

token 未设 → `403 token_not_set`；token 不对 → `403 token_mismatch`；脚本名空 → `400 name_required`。这三条都是故意用不同 code，方便快捷指令里分支处理。

**给安装起个名字**：`config.set{"key":"client_name","value":"LC主装"}`，之后 `/whoami` 和 `/quick?action=help` 都会带回来，多个装法并存时一眼看出是谁答的。

---

## methods | 5. RPC 方法全表

调用方式统一是 JSON-RPC 2.0，包在信封里 POST 到 `/rpc`：

```json
{"jsonrpc":"2.0","id":1,"method":"<方法名>","params":{...}}
```

**索引（一行一个，先看这里再翻详情）**

{{METHODS_INDEX}}

**详情**（中文摘要 + 英文原文 + 参数 + 返回 + 可直接改的示例）

{{METHODS}}

---

## scripts | 6. 脚本层

### 6.1 它是什么

一段脚本 = 一次 RPC 里跑完的一组动作。把"找元素→点→等→再读"打包，省掉五次网络往返，也省掉调用方的上下文。

脚本**不是**新语言：正文是动作数组或者一小段受控逻辑，只能通过白名单调方法，调不到白名单外的（`reset`、`config.set` 之类一律拒绝，防止脚本把自己玩死）。

### 6.2 存、删、跑

```
script.list                                  # 有哪些、来源、版本、sha、声明的路线
script.save{"name":"x","code":"..."}         # 先编译再落盘，语法不过直接拒
script.run{"name":"acceptance"}              # 跑
script.run{"code":"..."}                     # 内联跑（不落盘，调完就没）
script.delete{"name":"x"}
script.reload                                # 恢复内置三条
```

`script.run` 的关键参数：

| 参数 | 含义 |
| --- | --- |
| `code` / `name` | 二选一，`code` 优先（内联调试用） |
| `timeout_ms` | 整段脚本的墙钟上限，默认 20000，范围 500~120000 |
| `max_calls` | 允许调用子方法的次数上限，默认 120，范围 1~600。防死循环 |
| `args` | 传给脚本的任意 JSON，脚本里自己取 |

返回里 `calls` `total_ms` `budget_ms` `logs` `sha256` 都会给，失败时 `ok:false` 且带原因——**先看 `logs`，不要猜**。

### 6.3 什么能调，什么不能

{{SCRIPTS_CALLABLE}}

白名单是运行时真值（`script.list` 返回的 `callable` 数组），本文件由它生成，所以不会过期。

### 6.4 双路线（fast / ai）

同一个脚本可以有两条实现路线：

- **fast**：纯合成手势 + 已知坐标/ref，几百毫秒，但页面变了就失效。
- **ai**：边走边读，慢，但页面改版也能走通。

脚本头注释声明自己支持哪几条：

```swift
// @intent  夜里自动把亮度调暗并确认微信没在录音
// @routes  fast, ai
// @fast    合成手势，依赖底栏位置
// @requires quick_token?  no
```

调用方在 `script.run` 里传 `route` 指定走哪条；不传就走第一条声明的。脚本内部第一次、也是唯一一次可以回头问调用方要参数（"最多转身一次"，防止脚本和调用方互相等死）。

哪条路快、哪条路稳，不用问人，看实测：

```
script.stats            # 按 (脚本, 路线) 的真实数据
```

{{SCRIPTS_STATS}}

拿到 `p95_ms` 再决定默认走哪条：`avg` 会被一次偶发卡顿带偏，`p95` 说的是"十次里有九次不超过这个数"。

---

## icons | 7. 图标记忆库

底栏、工具栏、悬浮球里的那些**没有文字**的按钮，`page_source` 只能给你一个 `unlabeled` 的空壳和一堆 frame。靠位置点，界面一改版就错位。

`icon_memory` 就是为这个存在的：

| 操作 | 干什么 |
| --- | --- |
| `set` | 给某个位置/图形起名，记下 64 位视觉指纹 + 几何特征 |
| `match` | 按名字找回来：先查几何，再比指纹，两边都对才算命中 |
| `refresh` | 更新某个条目的指纹（图标换了皮肤但位置没变） |
| `list` | 列出记得的条目 |
| `delete` / `clear` | 删一条 / 清空 |

配合用法：

```
page_signature{"icons":true}      # 拿到本页所有无字图标的位置 + 指纹
icon_memory{"op":"match","label":"底栏第二个"}
```

要点：
- **双判**：只用几何会在换页时误命中，只用指纹会在缩放后误判，两个一起才稳。
- 指纹对亮度/压缩不敏感，但对"图标内容换了"敏感——所以改版后要 `refresh`。
- 记的是"这个 App 的这个地方是这个按钮"，不是全局坐标；换 App 不会串。

---

## reading | 8. 读屏四件套（以及到底判断、变化检测）

四个读法，各有各的价钱，用错就烧上下文：

| 方法 | 花多少 | 什么时候用 |
| --- | --- | --- |
| `elements` | 小（1–2k 字符） | **定位首选**：当前屏有什么、ref 在哪 |
| `page_source` | 大（长聊天页 20k+ 字符） | 需要结构：谁在谁里面、哪个可点 |
| `screen_text` | 中 | 树里没有的字（图片上的文字）；定位不要用它 |
| `page_signature` | 小 | 只想知道"还是不是同一页" |
| `screenshot` | 巨大 | 树和 OCR 都失灵（纯图形界面） |

**别用 `page_source` 当定位循环。** 定位一次，拿 `ref` 反复用——ref 在滚动和动画后依然有效。

**判断到底了没有**：`scroll_until_stable` 会滚到内容不再变化，并明确回报 `at_end` / `stable` / `budget_exhausted`。注意 `stable:true` 只说明"画面不动了"，不等于到底了：懒加载的页面也会先给你一段"不动"。

**判断动作有没有生效**：`page_diff` 只回变化区域的坐标，不回图。比"再读一遍全文对比"便宜一个数量级。

**等变化而不是干等**：`wait_change` 是事件驱动的（监听树变化），比 `wait{"ms":2000}` 快也准。`wait` 只在"确实没有更好的等待方式"时用。

**聊天页三件套**：
```
chat_anchors                     # 是否空闲、麦克风图标在不在、输入框在哪
chat_messages{"last":10}         # 一条一行，带左右方向
wait_change{"timeout_ms":3000}   # 等回复
```
先看 anchors 再输入，是这个顺序——不看 anchors 直接 `type`，很可能打在语音按钮上。

---

## workflows | 9. 典型工作流

### 9.1 读屏 → 定位 → 点击（最基本的一条）

```
1  device_info                              坐标空间和前台 App
2  page_source{"visible_only":true}         只看看得见的
3  find_element{"element_id":"发送"}        拿 ref（别抄 frame 去点）
4  tap{"ref":"e12"}                         点
5  page_diff                                验证真的变了
```

### 9.2 长列表滚到底

```
1  scroll_until_stable{"direction":"up","max_scrolls":6,"budget_ms":6000}
2  → at_end:true 就停；budget_exhausted:true 就再来一次
3  chat_messages{"last":30}                 一次读全，不要边滚边读
```

### 9.3 用快捷指令配一个"调暗并常亮"

1. 快捷指令 App → 新建 → 添加「获取 URL 内容」
2. URL：`http://127.0.0.1:8210/quick?action=dim&level=0.2`
3. 方法 GET；首次会弹"允许连接到 127.0.0.1"，选允许（只弹一次）
4. 再加一个动作：「获取 URL 内容」→ `http://127.0.0.1:8210/quick?action=idle&on=1`
5. 两个动作之间插「等待 1 秒」——`/quick` 同时只跑一个动作，不等会撞 `429`

想跑脚本，就在第 2 步换成
`http://127.0.0.1:8210/quick?action=script&name=acceptance&token=<你的 quick_token>`

### 9.4 一段脚本干完一串

```json
{"jsonrpc":"2.0","id":1,"method":"script.run","params":{
  "code":"tap 底栏消息; wait 500; find_and_tap 第一条; chat_anchors",
  "timeout_ms":15000,"max_calls":40}}
```

一次网络往返，内部 4 个动作。`calls` 会回报实际用了几次。

### 9.5 无字图标

```
1  page_signature{"icons":true}                       先看这一页有哪些无字图标
2  icon_memory{"op":"set","label":"底栏第二个"}       起名字（第一次）
3  icon_memory{"op":"match","label":"底栏第二个"}     之后直接用名字
```

### 9.6 卡住之后的恢复顺序

```
1  status                  还在不在、前台是谁
2  logs{"errors":true}     到底哪一步错了
3  help{"section":"errors"}  对一下错误码
4  reset                   重建无障碍连接（UI 通道真卡死时）
```

---

## errors | 10. 错误与恢复

{{ERRORS}}

**最重要的那一条：`TIMEOUT` 不等于失败。**
6 秒看门狗先回了，动作还在跑。此时**绝不能重试**——重试就是点第二下。正确动作：

```
logs{"text":"<方法名>"}     找 "⏱ ✓ <方法名>" 说明动作其实成功了
```

**二分排查**：一次只改一个变量。先只读（`page_source`），能读说明通道活着；再试无副作用的写（`set_brightness`）；最后才是点按。

**`reset` 的位置**：它是重建无障碍连接，会丢掉当前节点引用（之前拿到的 `ref` 全部失效）。所以它是最后手段，不是第一步。

---

## config | 11. 配置参考

```
config.get                   # 全部键 + 哪些被显式设过
config.set{"key":"...","value":...}     # 一次可传多个键
```

{{CONFIG}}

补充说明：
- `brightness_guard` 打开后，亮度改动会做"下限保护"——防止某个自动化把屏幕调到 0 之后自己看不见、人也救不回来。
- `read_settle_ms` 是每次读屏前的静置时间。界面动画多就调大，追速度就调小。
- `action_timeout_ms` 是单个 UI 动作的上限；整次 RPC 的上限固定 6 秒，两者别搞混。
- `quick_token` / `client_name` 是字符串型，只能通过加密通道写；`/manual` 里只显示"是否已设置"，**不回显值**。

---

## version | 12. 版本与更新

当前：**{{VERSION}}**

{{CHANGELOG}}

**升级注意**
- 换新包不丢数据：脚本、图标记忆、配置都在 Runner 的容器里。
- 换装法（LC ↔ 独立侧载）会换容器，等于清空，脚本记得先 `script.list` 导出。
- 版本号在 `/whoami`、`status`、App 首页三处一致；对不上说明你连的不是你以为的那个进程。

**这份文档本身**
- `GET /manual` 是它，`GET /manual?format=json` 是给 AI 的索引，`GET /manual?section=<slug>` 是单节。
- RPC 里也能问：`help{"section":"workflows"}`、`help{"method":"page_signature"}`。
- 内容由代码里的方法注册表 + 运行时白名单生成，不是手抄的，所以不会和实现脱节。
