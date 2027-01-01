import Foundation

struct ActionCommand {
    let name: String
    var x: Double?
    var y: Double?
    var direction: String?
    var distance: Double?
    var text: String?
    var duration: Double?
    var elementId: String?
    var elementType: String?
    var bundleId: String?
    var fast: Bool?
    var dragPathParams: [String: JSONValue]?
    var fromX: Double?
    var fromY: Double?
    var toX: Double?
    var toY: Double?
    var scale: Double?
    var velocity: String?
    var matchMode: String?
    var ref: String?
    var fromRef: String?
    var toRef: String?
    var submit: Bool?
    var via: String?
    var clear: Bool?
    var country: String?
    var url: String?
    // page_source scoping
    var maxDepth: Int?
    var maxElements: Int?
    var filterType: String?
    var filterLabel: String?
    var filterText: String?
    var includeOverlays: Bool?
    var visibleOnly: Bool?
    var maxChildren: Int?
    var skipProbes: Bool?
    var minNodes: Int?
    var bounded: Bool?
    var probeAX: Bool?
    /// "auto" (the rule: OCR when the tree shows nothing on screen),
    /// "always", or "never". Chosen in the console, per read.
    var ocrMode: String?
    // screenshot encoding
    var format: String?
    var quality: Double?
    // post-action settle check
    var settle: Bool?
    var pages: Int?
    var minLength: Int?
    var fresh: Bool?
    var enhanced: Bool?
    var source: String?
    var settleTimeout: Double?
    // host-side device controls (zhangduo additions: brightness / idle timer)
    var brightness: Double?
    var idleDisabled: Bool?
    // Untouched params, for methods that interpret their own schema
    // (config.get / config.set / flow.run). Everything else uses the typed
    // fields above so a typo surfaces as a typed nil instead of a silent miss.
    var rawParams: [String: JSONValue]?
    // 习惯固化（AI 红线）用到的开关
    /// Overrides a guard that would otherwise refuse the call.
    var force: Bool?
    /// Explicit opt-in for OCR once the guard has started warning.
    var allowOcr: Bool?
    /// elements: interactive nodes only (server default true).
    var interactiveOnly: Bool?
    /// elements: cap on returned nodes.
    var max: Int?
    // 系统设置页自动化（B 方案：真常亮）
    /// set_autolock: never / 30s / 1min / 2min / 3min / 4min / 5min（永不 / 30 秒 / 1 分钟…也认）。
    var autolockValue: String?
    /// set_autolock: 改完是否回到调用前的前台 App（默认 true）。
    var restoreApp: Bool?
    // 区域 OCR：只识别这一块（屏幕点，"x,y,w,h"）；给了就裁剪后再识别。
    var region: String?
    /// elements: "auto" (default, falls back to a limited-tree read on long lists),
    /// "tree" (force one full snapshot), "visible_list" / "bounded" (force that path).
    var readMode: String?

    init(method: String, params: [String: JSONValue]?) {
        self.name = method
        self.x = params?["x"]?.doubleValue
        self.y = params?["y"]?.doubleValue
        self.direction = params?["direction"]?.stringValue
        self.distance = params?["distance"]?.doubleValue
        self.text = params?["text"]?.stringValue
        self.duration = params?["duration"]?.doubleValue
        self.elementId = params?["element_id"]?.stringValue
        self.elementType = params?["element_type"]?.stringValue
        self.bundleId = params?["bundle_id"]?.stringValue
        self.fast = params?["fast"]?.boolValue
        self.dragPathParams = method == "drag" && params?["points"] != nil ? params : nil
        self.fromX = params?["from_x"]?.doubleValue
        self.fromY = params?["from_y"]?.doubleValue
        self.toX = params?["to_x"]?.doubleValue
        self.toY = params?["to_y"]?.doubleValue
        self.scale = params?["scale"]?.doubleValue
        self.velocity = params?["velocity"]?.stringValue
        self.matchMode = params?["match"]?.stringValue
        self.ref = params?["ref"]?.stringValue
        self.fromRef = params?["from_ref"]?.stringValue
        self.toRef = params?["to_ref"]?.stringValue
        self.submit = params?["submit"]?.boolValue
        self.via = params?["via"]?.stringValue
        self.clear = params?["clear"]?.boolValue
        self.format = params?["format"]?.stringValue
        self.quality = params?["quality"]?.doubleValue
        self.country = params?["country"]?.stringValue
        self.url = params?["url"]?.stringValue
        self.settle = params?["settle"]?.boolValue
        self.pages = params?["pages"]?.intValue
        self.minLength = params?["min_length"]?.intValue
        self.fresh = params?["fresh"]?.boolValue
        self.enhanced = params?["enhanced"]?.boolValue
        self.source = params?["source"]?.stringValue
        self.settleTimeout = params?["settle_timeout"]?.doubleValue
        self.brightness = params?["brightness"]?.doubleValue
        self.idleDisabled = params?["disabled"]?.boolValue

        self.maxDepth = params?["max_depth"]?.intValue
        self.maxElements = params?["max_elements"]?.intValue
        self.visibleOnly = params?["visible_only"]?.boolValue
        self.maxChildren = params?["max_children"]?.intValue
        self.skipProbes = params?["skip_probes"]?.boolValue
        self.minNodes = params?["min_nodes"]?.intValue
        self.bounded = params?["bounded"]?.boolValue
        self.probeAX = params?["probe_ax"]?.boolValue
        self.ocrMode = params?["ocr_mode"]?.stringValue
        // filter can be a nested object {type,label,text} or top-level keys.
        let filter = params?["filter"]?.objectValue
        self.filterType = filter?["type"]?.stringValue ?? params?["filter_type"]?.stringValue
        self.filterLabel = filter?["label"]?.stringValue ?? params?["filter_label"]?.stringValue
        self.filterText = filter?["text"]?.stringValue ?? params?["filter_text"]?.stringValue
        self.includeOverlays = params?["include_overlays"]?.boolValue
        self.force = params?["force"]?.boolValue
        self.allowOcr = params?["allow_ocr"]?.boolValue
        self.interactiveOnly = params?["interactive_only"]?.boolValue
        self.max = params?["max"]?.intValue
        self.autolockValue = params?["value"]?.stringValue
        self.restoreApp = params?["restore_app"]?.boolValue
        self.region = params?["region"]?.stringValue
        self.readMode = params?["read_mode"]?.stringValue
        self.rawParams = params
    }
}
