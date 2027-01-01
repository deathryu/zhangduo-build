//
//  ScriptSchemaCheck.swift
//  iCTRLUITests
//
//  action 模型的校验器：脚本声明 input_schema 后，script.run 在启动脚本之前用这里
//  把参数过一遍。刻意只支持 JSON Schema 的一个子集——校验器自己变成第二个 bug 来源时，
//  「参数不靠猜」省下的时间会被它的误报全吃回去。
//
//  错误消息里不回显字符串参数的原值：参数可能装的是密码类内容，一条校验失败
//  不该把它带进日志。
//

import Foundation

enum ScriptSchemaCheck {

    struct Outcome {
        var args: [String: Any]
        var errors: [String]
        var filled: [String]
    }

    /// 解析契约文本。必须是一个 JSON 对象，否则返回 nil（调用方据此判定「不强制」）。
    static func parse(_ text: String?) -> [String: Any]? {
        guard let t = text, let blob = t.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: blob)) as? [String: Any]
        else { return nil }
        return obj
    }

    static func properties(_ schema: [String: Any]) -> [String: Any] {
        (schema["properties"] as? [String: Any]) ?? [:]
    }

    static func propertyNames(_ schema: [String: Any]) -> [String] {
        properties(schema).keys.sorted()
    }

    static func requiredNames(_ schema: [String: Any]) -> [String] {
        ((schema["required"] as? [Any]) ?? []).compactMap { $0 as? String }
    }

    /// JSONSerialization 出来的布尔是 __NSCFBoolean。用 objCType 判而不是 `is Bool`——
    /// 后者对 NSNumber(1) 也成立，会把整数悄悄当成真假值。
    private static func isBool(_ v: Any) -> Bool {
        guard let n = v as? NSNumber else { return false }
        let code = n.objCType.pointee
        return code == Int8(99) || code == Int8(66)
    }

    private static func typeMatches(_ value: Any, _ wanted: String) -> Bool {
        switch wanted {
        case "string": return value is String
        case "boolean": return isBool(value)
        case "integer":
            guard let n = value as? NSNumber, !isBool(value) else { return false }
            return n.doubleValue == n.doubleValue.rounded()
        case "number":
            return (value as? NSNumber) != nil && !isBool(value)
        case "array": return value is [Any]
        case "object": return value is [String: Any]
        case "null": return value is NSNull
        default: return true
        }
    }

    private static func describe(_ v: Any) -> String {
        if isBool(v) { return "a boolean" }
        if let n = v as? NSNumber { return "the number " + n.stringValue }
        if v is String { return "a string" }
        if v is [Any] { return "an array" }
        if v is [String: Any] { return "an object" }
        if v is NSNull { return "null" }
        return "an unsupported value"
    }

    /// enum 候选与实参的比较。只比字面量，不打印原值——同一个理由：不回显。
    private static func sameValue(_ a: Any, _ b: Any) -> Bool {
        if isBool(a) || isBool(b) {
            return isBool(a) && isBool(b)
                && (a as? NSNumber)?.boolValue == (b as? NSNumber)?.boolValue
        }
        if let x = a as? NSNumber, let y = b as? NSNumber {
            return x.doubleValue == y.doubleValue
        }
        if let x = a as? String, let y = b as? String { return x == y }
        return false
    }

/// 校验并按需填默认值。errors 非空时调用方应当直接拒掉这次 run，
    /// 不要把可疑参数送进脚本再让它自己撞墙。
    static func coerce(_ given: [String: Any], schema: [String: Any]) -> Outcome {
        var args = given
        var errors: [String] = []
        var filled: [String] = []
        let props = properties(schema)

        for key in requiredNames(schema) where args[key] == nil {
            if let spec = props[key] as? [String: Any], let def = spec["default"] {
                args[key] = def
                filled.append(key)
            } else {
                errors.append("missing required " + key)
                continue
            }
        }

        for (key, rawSpec) in props {
            guard let spec = rawSpec as? [String: Any] else { continue }
            if args[key] == nil, let def = spec["default"] {
                args[key] = def
                filled.append(key)
                continue
            }
            guard let value = args[key], !(value is NSNull) else { continue }

            if let type = spec["type"] as? String, !typeMatches(value, type) {
                errors.append(key + " should be " + type + ", got " + describe(value))
                continue
            }
            if let allowed = spec["enum"] as? [Any], !allowed.isEmpty,
               !allowed.contains(where: { sameValue($0, value) }) {
                errors.append(key + " is not one of the declared values")
            }
            if let n = value as? NSNumber, !isBool(value) {
                if let lo = spec["minimum"] as? NSNumber, n.doubleValue < lo.doubleValue {
                    errors.append(key + " must be >= " + lo.stringValue)
                }
                if let hi = spec["maximum"] as? NSNumber, n.doubleValue > hi.doubleValue {
                    errors.append(key + " must be <= " + hi.stringValue)
                }
            }
            if let s = value as? String {
                if let lo = spec["minLength"] as? NSNumber, s.count < lo.intValue {
                    errors.append(key + " must be at least " + lo.stringValue + " characters")
                }
                if let hi = spec["maxLength"] as? NSNumber, s.count > hi.intValue {
                    errors.append(key + " must be at most " + hi.stringValue + " characters")
                }
            }
        }
        return Outcome(args: args, errors: errors, filled: filled.sorted())
    }

    /// 一份能直接拿去调的示例参数：有 default 就用 default，required 的按 type 给占位。
    static func exampleArgs(_ schema: [String: Any]) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        let props = properties(schema)
        let required = Set(requiredNames(schema))
        for (key, rawSpec) in props {
            guard let spec = rawSpec as? [String: Any] else { continue }
            if let def = spec["default"] {
                out[key] = ZhangduoScriptStore.jsonValue(def)
                continue
            }
            guard required.contains(key) else { continue }
            switch (spec["type"] as? String) ?? "string" {
            case "boolean": out[key] = .bool(false)
            case "integer", "number": out[key] = .int(0)
            case "array": out[key] = .array([])
            case "object": out[key] = .object([:])
            default: out[key] = .string("<" + key + ">")
            }
        }
        return out
    }
}
