import AgentHubCore
import Foundation
import Yams

// Observation only. This deliberately does not pretend to be a restricted
// adapter: compose has already resolved aliases before returning this tree.
func observe(_ head: String, includeFieldValues: Bool = true) -> [String: Any] {
    do {
        guard let root = try Yams.compose(yaml: head + "\n", .default, .default, .utf8) else {
            return ["syntaxAccepted": true, "kind": "empty"]
        }
        var result: [String: Any] = ["syntaxAccepted": true]
        switch root {
        case .scalar: result["kind"] = "scalar"
        case .sequence: result["kind"] = "sequence"
        case .alias: result["kind"] = "alias"
        case .mapping(let pairs):
            result["kind"] = "mapping"
            result["pairs"] = pairs.count
            var fields: [String: String] = [:]
            for pair in pairs {
                if let key = pair.key.scalar?.string,
                   ["name", "description", "disable-model-invocation"].contains(key),
                   let value = pair.value.scalar {
                    fields[key] = value.string
                }
            }
            if includeFieldValues {
                result["fields"] = fields
            } else {
                result["fieldUTF8Lengths"] = fields.mapValues { $0.utf8.count }
            }
        }
        return result
    } catch {
        return ["syntaxAccepted": false, "error": String(String(describing: error).prefix(1000))]
    }
}

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "--resource" {
    let label = arguments[2]
    let head: String
    switch label {
    case "depth-128", "depth-1100":
        let depth = label == "depth-128" ? 128 : 1100
        head = "extra: " + String(repeating: "[", count: depth) + "leaf" + String(repeating: "]", count: depth)
    case "aliases-512":
        head = "base: &a leaf\nextra: [" + Array(repeating: "*a", count: 512).joined(separator: ", ") + "]"
    case "alias-dag-8":
        head = "a: &a [leaf]\n" + (1...8).map { index in
            let previous = index == 1 ? "a" : "a\(index - 1)"
            return "a\(index): &a\(index) [*\(previous), *\(previous), *\(previous), *\(previous)]"
        }.joined(separator: "\n")
    case "bytes-at-limit", "bytes-over-limit":
        let length = SkillPackageLimits.maxFileBytes + (label == "bytes-over-limit" ? 1 : 0)
        head = "description: " + String(repeating: "a", count: length - 13)
    default: fatalError("unknown controlled resource fixture")
    }
    // Only a byte admission gate is proven here; there is no pre-compose depth
    // or alias event hook in Yams's public Swift Parser API.
    var result: [String: Any] = ["case": label, "headBytes": head.utf8.count]
    if head.utf8.count > SkillPackageLimits.maxFileBytes {
        result["admission"] = "rejected-before-yams"
    } else {
        result["admission"] = "passed-byte-gate"
        result["yams"] = observe(head, includeFieldValues: false)
    }
    let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
} else if arguments.count == 2 {
    let data = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
    let fixtures = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
    let rows: [[String: Any]] = fixtures.map { fixture in
        let markdown = fixture["markdown"] as! String
        let legacy = SkillFrontmatterParser.parse(markdown)
        return [
            "id": fixture["id"]!, "legacyAccepted": legacy.issues.isEmpty,
            "legacyIssues": legacy.issues, "legacyName": legacy.name as Any? ?? NSNull(),
            "legacyDescription": legacy.description as Any? ?? NSNull(),
            "legacyDisable": legacy.disableModelInvocation as Any? ?? NSNull(),
            "bodyUTF8": Array(legacy.body.utf8),
            "yams": fixture["head"].map { observe($0 as! String) } ?? ["skipped": "outer delimiter/control fixture"],
        ]
    }
    print(String(decoding: try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
} else {
    fatalError("usage: yaml-shadow <fixtures.json> | --resource <controlled-case>")
}
