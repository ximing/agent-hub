import Foundation

public struct VariableDraft: Equatable, Identifiable, Sendable {
    public var name: String
    public var value: String
    public var required: Bool
    public var detail: String?
    /// True when the row was added by hand and is not only a `{{name}}` match.
    public var manual: Bool

    public var id: String { name }

    public init(name: String, value: String, required: Bool, detail: String?, manual: Bool) {
        self.name = name
        self.value = value
        self.required = required
        self.detail = detail
        self.manual = manual
    }
}

public struct PromptRenderResult: Equatable, Sendable {
    public var text: String
    public var missingRequired: [String]

    public init(text: String, missingRequired: [String]) {
        self.text = text
        self.missingRequired = missingRequired
    }
}

public enum PromptText {
    private static func pattern() -> Regex<(Substring, Substring)> {
        /\{\{([A-Za-z_][A-Za-z0-9_]*)\}\}/
    }

    public static func names(in body: String) -> [String] {
        var seen: [String] = []
        for match in body.matches(of: pattern()) {
            let name = String(match.output.1)
            if !seen.contains(name) {
                seen.append(name)
            }
        }
        return seen
    }

    /// Literal replacement only. Inserted values are not scanned again and are not executed.
    /// If a name is declared more than once, its first declaration is used consistently.
    public static func render(body: String, variables: [VariableDraft]) -> PromptRenderResult {
        var effective: [VariableDraft] = []
        for variable in variables where !effective.contains(where: { $0.name == variable.name }) {
            effective.append(variable)
        }
        let missing = effective.filter { $0.required && $0.value.isEmpty }.map(\.name)
        var result = ""
        var cursor = body.startIndex
        for match in body.matches(of: pattern()) {
            result += body[cursor..<match.range.lowerBound]
            let name = String(match.output.1)
            if let variable = effective.first(where: { $0.name == name }),
               !(variable.required && variable.value.isEmpty) {
                result += variable.value
            } else {
                result += body[match.range]
            }
            cursor = match.range.upperBound
        }
        result += body[cursor...]
        return PromptRenderResult(text: result, missingRequired: missing)
    }

    public static func slugify(_ title: String) -> String {
        var result = ""
        var dash = false
        for scalar in title.lowercased().unicodeScalars {
            let value = scalar.value
            let alphanumeric = (48...57).contains(value) || (97...122).contains(value)
            if alphanumeric {
                result.unicodeScalars.append(scalar)
                dash = false
            } else if !result.isEmpty && !dash {
                result.unicodeScalars.append("-")
                dash = true
            }
        }
        while result.hasSuffix("-") {
            result.removeLast()
        }
        return result
    }

    public static func isSlug(_ value: String) -> Bool {
        value.wholeMatch(of: /^[a-z0-9]+(?:-[a-z0-9]+)*$/) != nil
    }

    public static func isVariableName(_ value: String) -> Bool {
        value.wholeMatch(of: /^[A-Za-z_][A-Za-z0-9_]*$/) != nil
    }
}
