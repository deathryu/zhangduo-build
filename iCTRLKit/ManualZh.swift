import Foundation

/// 中文手册的「人工那半边」。
///
/// `RPCMethodRegistry` 里每个方法已有极详尽的英文描述（那是精确技术描述，翻译必然失真），
/// 这里只补三样东西：一句话中文用途、分组、一条最短示例。手册生成器把两边拼在一起，
/// 英文原文与中文摘要并排——AI 读细节，人读摘要。
///
/// 放在独立的表里、按方法名索引，而不是逐个改 53 处 `RPCMethodDef(...)` 调用点：
/// 一次改动面最小，且新增方法忘了补这里时，手册会显式标「（无中文摘要）」而不是崩掉。
enum ManualZh {

    struct Entry {
        let zh: String
        let group: String
        let example: String?
        init(_ zh: String, _ group: String, _ example: String? = nil) {
            self.zh = zh
            self.group = group
            self.example = example
        }
    }

    /// 手册里的分组顺序。
    static let groupOrder: [String] = [
        "协议与认证", "读屏与感知", "操作与输入", "应用", "系统", "脚本", "图标记忆库", "诊断与恢复", "其他",
    ]

    static let entries: [String: Entry] = [
        // ── 读屏与感知 ────────────────────────────────────────────────
        "elements": Entry(
            "轻量元素清单：只回 ref / type / label / frame，1–2k 字符，比 page_source 小一个数量级。默认只给看得见的可交互项，用来定位和确认当前屏有什么。长列表页（客户端 6 秒超时那种）自动只读屏上可见的行，返回里 read_mode 说明走的哪条路，read_mode:\"tree\" 可强制读整棵树。",
            "读屏与感知",
            #"{"jsonrpc":"2.0","id":1,"method":"elements","params":{"interactive_only":true,"max":60}}"#),


        // ── 协议与认证 ────────────────────────────────────────────────
        "config": Entry(
            "服务器设置与已授权会话管理：改端口 / 开局域网 / 撤销会话 / 停服务。",
            "协议与认证",
            #"{"jsonrpc":"2.0","id":1,"method":"config","params":{}}"#),
        "config.get": Entry(
            "读配置快照：全部配置键的当前值 + 哪些被显式设过。",
            "协议与认证",
            #"{"jsonrpc":"2.0","id":1,"method":"config.get","params":{}}"#),
        "config.set": Entry(
            "改配置：亮度下限、动作超时、quick_token、client_name 等，一次可传多个键。",
            "协议与认证",
            #"{"jsonrpc":"2.0","id":1,"method":"config.set","params":{"key":"quick_token","value":"ma2026qd"}}"#),
        "device_info": Entry(
            "设备与坐标空间：屏幕点数、缩放比、前台 App、服务端能力清单。任何要算坐标的动作之前先调它。",
            "协议与认证",
            #"{"jsonrpc":"2.0","id":1,"method":"device_info","params":{}}"#),
        "stream_ticket": Entry(
            "领一张一次性、约 60 秒的票，用于取 /logs* 的原始字节（那些是浏览器直连的 GET）。",
            "协议与认证"),
        "status": Entry(
            "Runner 自身状态：版本、前台应用、运行时长、还剩多少后台时间。",
            "协议与认证",
            #"{"jsonrpc":"2.0","id":1,"method":"status","params":{}}"#),
        "help": Entry(
            "取中文说明书：整篇 / 索引 / 单方法 / 单节，四种粒度。",
            "协议与认证",
            #"{"jsonrpc":"2.0","id":1,"method":"help","params":{"method":"page_signature"}}"#),

        // ── 读屏与感知 ────────────────────────────────────────────────
        "page_source": Entry(
            "读无障碍/视图树（元素类型、label、identifier、frame 点坐标）——用来理解布局，不要拿它当定位点击的循环。",
            "读屏与感知",
            #"{"jsonrpc":"2.0","id":1,"method":"page_source","params":{"visible_only":true,"max_elements":300}}"#),
        "screen_text": Entry(
            "OCR 读屏上文字，补树里没有的（图片里的字）。给 region（\"x,y,w,h\"，屏幕点）就只读其中一块，返回坐标仍按整屏算。",
            "读屏与感知"),
        "screenshot": Entry(
            "截屏返回 base64 JPEG/PNG，只在树里找不到元素或要看视觉细节时用。",
            "读屏与感知"),
        "page_signature": Entry(
            "页面指纹：判断「还是不是同一页」，附锚点与各段耗时；加 icons:true 才额外返回无字图标的位置与图形指纹（默认关，省一次截图和逐个绘制）。",
            "读屏与感知",
            #"{"jsonrpc":"2.0","id":1,"method":"page_signature","params":{"icons":true}}"#),
        "page_diff": Entry(
            "两次读取之间的变化区域坐标（不传图），用于判断动作到底有没有生效。",
            "读屏与感知"),
        "chat_anchors": Entry(
            "聊天页锚点：是否空闲、麦克风在不在、输入框位置——判断「能不能安全输入」。",
            "读屏与感知",
            #"{"jsonrpc":"2.0","id":1,"method":"chat_anchors","params":{}}"#),
        "chat_messages": Entry(
            "读聊天消息：方向（左右）、条数、摘要一行一条，一次取完不循环。",
            "读屏与感知",
            #"{"jsonrpc":"2.0","id":1,"method":"chat_messages","params":{"last":10}}"#),
        "wait_change": Entry(
            "等到页面真的变化（事件驱动），代替死等固定秒数。",
            "读屏与感知"),
        "scroll_until_stable": Entry(
            "一直滚到内容不再变化，并明确告诉你「到底了没有」。",
            "读屏与感知"),
        "find_element": Entry(
            "按 label / identifier 找元素，返回可复用的 ref（跨滚动与动画有效，不用算坐标）。",
            "读屏与感知",
            #"{"jsonrpc":"2.0","id":1,"method":"find_element","params":{"element_id":"发送"}}"#),
        "stream": Entry(
            "连拍若干帧 JPEG；默认只回变化的帧，可当零 token 的变化探针用。",
            "读屏与感知"),
        "logs": Entry(
            "读运行日志（可按文本过滤、只看错误）：确认动作到底成功还是失败。",
            "读屏与感知",
            #"{"jsonrpc":"2.0","id":1,"method":"logs","params":{"errors":true,"max_elements":30}}"#),

        // ── 操作与输入 ────────────────────────────────────────────────
        "tap": Entry(
            "点击：给 element ref（推荐）或 x/y；fast 模式不等界面稳定。",
            "操作与输入",
            #"{"jsonrpc":"2.0","id":1,"method":"tap","params":{"ref":"e12"}}"#),
        "double_tap": Entry("双击。", "操作与输入"),
        "long_press": Entry("长按（可指定时长）。", "操作与输入"),
        "swipe": Entry("滑动：方向 + 距离 + 时长。", "操作与输入"),
        "page": Entry("翻页滚动（down / up），比 swipe 更稳。", "操作与输入"),
        "type": Entry(
            "输入文字（可带回车提交），先确保输入框已聚焦。",
            "操作与输入",
            #"{"jsonrpc":"2.0","id":1,"method":"type","params":{"text":"你好","submit":true}}"#),
        "clear_text": Entry("清空输入框。", "操作与输入"),
        "drag": Entry("拖拽（多段路径，可带保持时间）。", "操作与输入"),
        "wait": Entry("等固定时长，只在没有更聪明的等待方式时用。", "操作与输入"),
        "gesture": Entry("复杂手势：捏合缩放、旋转、速度、起点终点。", "操作与输入"),
        "find_and_tap": Entry("找到并点击，一步完成。", "操作与输入",
            #"{"jsonrpc":"2.0","id":1,"method":"find_and_tap","params":{"element_id":"发送"}}"#),
        "home": Entry("回主屏。", "操作与输入"),
        "lock": Entry("锁屏。", "操作与输入"),
        "unlock": Entry("解锁（需要设备无密码或已在可信状态）。", "操作与输入"),
        "is_locked": Entry("查是否锁屏。", "操作与输入"),
        "set_unlock_password": Entry("存设备解锁密码（4–12 位数字，Keychain 一份、内存一份）。密码不回显、不进日志与 elements。", "操作与输入"),
        "clear_unlock_password": Entry("忘掉解锁密码：Keychain、内存、失败计数一起清。", "操作与输入"),
        "unlock_status": Entry("只读：存没存密码、上次结果、还能试几次。", "操作与输入"),
        "unlock_now": Entry("用存好的密码解锁：亮屏 → 上滑 → 点数字 → 确认解锁。必返 attempted / succeeded / reason；连续失败 2 次即停；Face ID 与指纹不绕；重启后首次解锁不尝试。", "操作与输入"),

        // ── 应用 ─────────────────────────────────────────────────────
        "list_apps": Entry("列出已安装应用（bundle id + 显示名）。", "应用"),
        "resolve_app": Entry("按名字模糊找 bundle id。", "应用"),
        "launch_app": Entry("启动应用。", "应用",
            #"{"jsonrpc":"2.0","id":1,"method":"launch_app","params":{"bundle_id":"com.tencent.xin"}}"#),
        "activate_app": Entry("把已在后台的应用切回前台（比 launch_app 快，不重启）。", "应用"),
        "terminate_app": Entry("杀掉应用进程。", "应用"),
        "app_recent": Entry("最近用过的应用。", "应用"),
        "app_cache": Entry("学到的应用名缓存（bundle → 显示名，最多 400 条）。", "应用"),

        // ── 系统 ─────────────────────────────────────────────────────
        "set_brightness": Entry(
            "设屏幕亮度 0~1，带下限保护并回读校验（返回 read_back_matches_request）。",
            "系统",
            #"{"jsonrpc":"2.0","id":1,"method":"set_brightness","params":{"brightness":0.3}}"#),
        "get_brightness": Entry("读当前亮度。", "系统"),
        "set_idle_timer": Entry(
            "关/开自动锁屏（常亮），只影响本 Runner 进程。",
            "系统",
            #"{"jsonrpc":"2.0","id":1,"method":"set_idle_timer","params":{"disabled":true}}"#),
        "pasteboard_get": Entry("读剪贴板。", "系统"),
        "set_autolock": Entry(
            "把系统「设置 → 显示与亮度 → 自动锁定」改成指定值（never/30s/1min…），真常亮，Runner 退后台也有效；只动这一个开关，改完回读确认，读不回来就 applied=false 并说明原因。",
            "系统",
            #"{"jsonrpc":"2.0","id":1,"method":"set_autolock","params":{"value":"never"}}"#),

        // ── 脚本 ─────────────────────────────────────────────────────
        "script.list": Entry(
            "装了哪些脚本：来源、版本、sha、声明的路线与意图。",
            "脚本",
            #"{"jsonrpc":"2.0","id":1,"method":"script.list","params":{}}"#),
        "script.save": Entry(
            "保存脚本（先编译再落盘，语法不过直接拒）。",
            "脚本"),
        "script.delete": Entry("删除本地脚本。", "脚本"),
        "script.reload": Entry("重载内置脚本。", "脚本"),
        "script.schema": Entry("一个脚本的参数契约：input_schema、必填项、可直接拿去调的示例参数、输出声明。enforced=true 表示 script.run 会在脚本启动前按它校验。", "脚本"),
        "script.run": Entry(
            "跑脚本：可带 route（fast / ai）与 params；脚本一次只能请求一次参数。",
            "脚本",
            #"{"jsonrpc":"2.0","id":1,"method":"script.run","params":{"name":"acceptance"}}"#),
        "script.stats": Entry(
            "按「脚本 × 路线」看真实速度：runs / ok / fail / avg_ms / p95_ms。",
            "脚本",
            #"{"jsonrpc":"2.0","id":1,"method":"script.stats","params":{}}"#),

        // ── 图标记忆库 ────────────────────────────────────────────────
        "icon_memory": Entry(
            "无字图标的记忆库：set / match / refresh / list / delete / clear，几何 + 64bit 视觉指纹双判。",
            "图标记忆库",
            #"{"jsonrpc":"2.0","id":1,"method":"icon_memory","params":{"op":"match","label":"底栏第二个"}}"#),

        // ── 诊断与恢复 ────────────────────────────────────────────────
        "doctor": Entry("自检：把可疑状态列清楚并给出修复建议。", "诊断与恢复"),
        "cleanup": Entry("清理运行残留（临时状态、缓存）。", "诊断与恢复"),
        "reset": Entry(
            "重建无障碍连接——UI 通道卡住时的唯一出路。",
            "诊断与恢复",
            #"{"jsonrpc":"2.0","id":1,"method":"reset","params":{}}"#),
    ]

    static func entry(_ name: String) -> Entry? { entries[name] }

    /// 缺人工摘要时的回退：英文描述的第一句。
    static func fallbackSummary(_ description: String) -> String {
        let firstSentence = description.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: true)
            .first.map(String.init) ?? description
        return String(firstSentence.prefix(140))
    }

    static func group(_ name: String, fallback: String = "其他") -> String {
        entries[name]?.group ?? fallback
    }

    /// 没有人工示例时，按必填参数生成一条骨架，至少能直接粘走改。
    static func skeletonExample(name: String, requiredParams: [String]) -> String {
        if requiredParams.isEmpty {
            return "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\(name)\",\"params\":{}}"
        }
        let body = requiredParams.map { "\"\($0)\":\"<\($0)>\"" }.joined(separator: ",")
        return "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"\(name)\",\"params\":{\(body)}}"
    }
}
/// AI 使用红线（R1–R6）与方法级使用禁忌的唯一真相。
///
/// 说明书第 0 章、`/manual?format=json` 的 `ai_rules`、`/whoami` 的摘要、以及动作返回值里的
/// `prefer` / `warning` 都从这里取同一份文案：改一处，四个出口一起变，不会出现文档说一套、
/// 返回值说另一套。
enum ManualRules {

    /// 规则版本：文案改一次加一。调用方据此判断自己读到的是不是新的一版。
    static let version = "1"

    struct Rule {
        let id: String
        let text: String
    }

    /// 六条红线，顺序即优先级。
    static let rules: [Rule] = [
        Rule(id: "R1", text: "动手之前先读结构：page_source{visible_only:true} 或 elements，禁止用截图或 OCR 代替定位。"),
        Rule(id: "R2", text: "OCR 只做兜底：同一页先 find_element 明确 not found，才允许 screen_text；用完立刻回到元素树。"),
        Rule(id: "R3", text: "禁止盲拖：每次滑动前说清在找什么，滑完用 page_signature / page_diff 验证；连续两次没变化必须停。"),
        Rule(id: "R4", text: "长列表一次到底：用 scroll_until_stable，不许边滚边读。"),
        Rule(id: "R5", text: "定位只用 ref，不抄 frame / 坐标去点。"),
        Rule(id: "R6", text: "要点的东西树里没有：先 elements{interactive_only:true} 或 page_source 全量再判断，不要直接上 OCR。"),
    ]

    /// 一行摘要：塞进 /whoami 与首次响应，不读文档也能先看到。
    static var digest: String {
        "AI 红线 v\(version)——R1 先读树（elements / page_source{visible_only:true}）· R2 OCR 只做兜底（同页 find_element 明确 not found 之后）· "
            + "R3 禁止盲滑（滑完用 page_signature / page_diff 验证，连续两次没变化必须停；连续 3 次没动后下一次手势会被拒，force:true 放行）· R4 长列表用 scroll_until_stable，边滚边读是错的 · "
            + "R5 只用 ref 定位 · R6 树里没有先全量读树，不要直接 OCR。全文：GET /manual?section=airules"
    }

    struct MethodRule {
        let avoidWhen: String
        let prefer: String
    }

    /// 特例：真正会把人教错的那几个方法。
    private static let byMethod: [String: MethodRule] = [
        "elements": MethodRule(
            avoidWhen: "把 max 调到 60 以上，或拿它当全文读（要看全文用 page_source）",
            prefer: "定位和确认用这一条：ref + 位置，1–2k 字符"),
        "screen_text": MethodRule(
            avoidWhen: "元素树里已经有这些字（同页 find_element / elements 能拿到就不要 OCR）",
            prefer: "elements{interactive_only:true} 或 find_element → tap{ref}"),
        "screenshot": MethodRule(
            avoidWhen: "想读屏幕上的内容（一张图几十万字符，上下文一次就废了）",
            prefer: "elements / page_source{visible_only:true}；只有纯图形界面才截图"),
        "page_source": MethodRule(
            avoidWhen: "只想知道当前屏有哪些可点项（长页面 20k+ 字符），或拿它当定位循环",
            prefer: "elements{interactive_only:true}；要看层级结构再用 page_source"),
        "find_element": MethodRule(
            avoidWhen: "没确认 not found 就先换 OCR 或改点坐标",
            prefer: "elements{interactive_only:true} 先看清单，再 find_element 拿 ref"),
        "find_and_tap": MethodRule(
            avoidWhen: "元素树里没有这个元素时反复重试（它不会凭空出现）",
            prefer: "先 find_element 确认存在，再 tap{ref}"),
        "tap": MethodRule(
            avoidWhen: "用 x/y 盲点；悬浮窗、旋转、滚动都会让坐标偏",
            prefer: "tap{ref}"),
        "swipe": MethodRule(
            avoidWhen: "不知道要找什么就滑；同一屏连续滑两次页面没变化还在滑",
            prefer: "elements{visible_only:true} 先看结构，或 scroll_until_stable 一次到底"),
        "page": MethodRule(
            avoidWhen: "只想读当前屏就翻页（翻页会把 ref 全换掉）",
            prefer: "elements{visible_only:true}；确实要翻才翻"),
        "drag": MethodRule(
            avoidWhen: "用拖拽代替滚动去找元素",
            prefer: "scroll_until_stable，或 elements 定位后 tap{ref}"),
        "scroll_until_stable": MethodRule(
            avoidWhen: "只想读当前屏（这是滚到底的工具，会把页面带走）",
            prefer: "elements{visible_only:true} 读当前屏"),
        "page_signature": MethodRule(
            avoidWhen: "拿它当唯一依据判断页面内容（它只给 hash 和锚点）",
            prefer: "滑动前后比它，确认动作真的动了页面"),
        "page_diff": MethodRule(
            avoidWhen: "想读内容（它只回变化区域的坐标，不回文字）",
            prefer: "判断动作有没有生效；读内容用 elements / page_source"),
        "wait_change": MethodRule(
            avoidWhen: "用它代替读屏（等到了还是要读）",
            prefer: "元素树直接读一次；确实要等变化时才用"),
        "wait": MethodRule(
            avoidWhen: "用它猜动画时长（白等）",
            prefer: "wait_change 或直接读一次页面"),
        "type": MethodRule(
            avoidWhen: "先 tap 输入框再 type（键盘可能弹在别处）",
            prefer: "type 自带聚焦；要指定框就传 ref"),
        "pasteboard_get": MethodRule(
            avoidWhen: "拿它代替读屏或元素读取（跨 App 剪贴板会被系统拦）",
            prefer: "page_source / chat_messages 直接读文字"),
    ]

    /// 按组兜底：保证每个方法都拿得到两条，新方法忘了写特例也不会空着。
    private static func byGroup(_ group: String) -> MethodRule {
        switch group {
        case "协议与认证":
            return MethodRule(avoidWhen: "在一次动作序列里反复调用（每次多一个来回）",
                              prefer: "只读一次，值留着用")
        case "读屏与感知":
            return MethodRule(avoidWhen: "把它当定位循环，反复读同一屏",
                              prefer: "elements / page_source{visible_only:true} 读一次，拿 ref 复用")
        case "操作与输入":
            return MethodRule(avoidWhen: "用坐标盲点；悬浮窗和旋转会让坐标偏",
                              prefer: "tap{ref}")
        case "应用":
            return MethodRule(avoidWhen: "反复刷同一份清单确认 App 在不在",
                              prefer: "device_info / resolve_app 确认一次，后续直接用 bundle_id")
        case "系统":
            return MethodRule(avoidWhen: "用系统级动作绕过验证码、权限或安全提示",
                              prefer: "停下来交回人处理")
        case "脚本":
            return MethodRule(avoidWhen: "用脚本包一步动作（多一层解析和超时）",
                              prefer: "直接调对应的 RPC 方法")
        case "图标记忆库":
            return MethodRule(avoidWhen: "没先用 page_signature{visual:true} 确认，就 refresh 一遍",
                              prefer: "page_signature{icons:true} → icon_memory{op:match}")
        case "诊断与恢复":
            return MethodRule(avoidWhen: "一切正常时也顺手跑一遍",
                              prefer: "只在拿到 error 之后再调")
        default:
            return MethodRule(avoidWhen: "在确认结果前反复重试同一个调用",
                              prefer: "读一次返回值，再决定下一步")
        }
    }

    /// 某个方法的两句话。没有特例就按它的分组兜底。
    static func rule(for method: String) -> MethodRule {
        if let hit = byMethod[method] { return hit }
        return byGroup(ManualZh.group(method))
    }
}
