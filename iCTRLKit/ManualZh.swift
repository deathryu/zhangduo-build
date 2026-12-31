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
            "OCR 读屏上文字，补树里没有的（图片里的字）。",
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
