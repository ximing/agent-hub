import Foundation

public enum ContractDecodingError: Error, Equatable, Sendable {
    case unknownSchema(String)
    case invalid(String)
}

public struct Id: Equatable, Sendable, Hashable {
    public let raw: String

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard Self.isValid(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid id")
        }
        self.raw = raw
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }

    public static func isValid(_ raw: String) -> Bool {
        let pattern = #"^(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}|00000000-0000-0000-0000-000000000000)$"#
        return raw.range(of: pattern, options: .regularExpression) != nil
    }
}

extension Id: Codable {}

public struct DecimalString: Equatable, Sendable, Hashable {
    public let raw: String

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard Self.isValid(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid decimal string")
        }
        self.raw = raw
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }

    public static func isValid(_ raw: String) -> Bool {
        let bytes = Array(raw.utf8)
        guard let first = bytes.first else { return false }
        if first == UInt8(ascii: "0") { return bytes.count == 1 }
        return bytes.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
    }
}

extension DecimalString: Codable {}

public typealias Generation = DecimalString
public typealias Cursor = DecimalString

public struct IsoDateTime: Equatable, Sendable, Hashable {
    public let raw: String

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard Self.isValid(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid ISO-8601 datetime")
        }
        self.raw = raw
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }

    public static func isValid(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        func digit(_ index: Int) -> Bool {
            guard scalars.indices.contains(index) else { return false }
            let code = scalars[index].value
            return code >= 48 && code <= 57
        }
        func read(_ index: Int, _ count: Int) -> Int? {
            var number = 0
            for offset in 0..<count {
                let cursor = index + offset
                guard digit(cursor) else { return nil }
                number = number * 10 + Int(scalars[cursor].value - 48)
            }
            return number
        }
        func matches(_ index: Int, _ ascii: UInt32) -> Bool {
            scalars.indices.contains(index) && scalars[index].value == ascii
        }
        guard let year = read(0, 4), matches(4, 45), let month = read(5, 2), matches(7, 45), let day = read(8, 2),
              matches(10, 84), let hour = read(11, 2), matches(13, 58), let minute = read(14, 2), matches(16, 58),
              let second = read(17, 2)
        else { return false }
        var index = 19
        if matches(index, 46) {
            index += 1
            let start = index
            while digit(index) { index += 1 }
            if index == start { return false }
        }
        guard index < scalars.count else { return false }
        if scalars[index].value == 90 {
            if index != scalars.count - 1 { return false }
        } else if scalars[index].value == 43 || scalars[index].value == 45 {
            guard let zoneHour = read(index + 1, 2), matches(index + 3, 58), let zoneMinute = read(index + 4, 2),
                  index + 6 == scalars.count, (0...23).contains(zoneHour), (0...59).contains(zoneMinute)
            else { return false }
        } else {
            return false
        }
        guard (1...12).contains(month), (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second) else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone(identifier: "UTC")!
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components) else { return false }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year else { return false }
        guard back.month == month else { return false }
        return back.day == day
    }
}

extension IsoDateTime: Codable {}

public struct Sha256Hex: Equatable, Sendable, Hashable {
    public let raw: String

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard Self.isValid(raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid sha256")
        }
        self.raw = raw
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }

    public static func isValid(_ raw: String) -> Bool {
        guard raw.utf8.count == 64 else { return false }
        return raw.utf8.allSatisfy { byte in
            (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f"))
        }
    }
}

extension Sha256Hex: Codable {}

public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? container.decode(Double.self) {
            self = .number(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
            return
        }
        if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid JSON value")
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(value):
            try container.encode(value)
        case let .number(value):
            try container.encode(value)
        case let .string(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        }
    }
}

enum LogicalPaths {
    static func relativeIssue(_ value: String) -> String? {
        if value.isEmpty { return "logical relative path is empty" }
        if value.contains("\0") { return "logical relative path contains a null byte" }
        if value.contains("\\") { return "logical relative path contains a backslash" }
        if value.hasPrefix("/") { return "logical relative path is absolute" }
        if let first = value.unicodeScalars.first, (65...90).contains(first.value) || (97...122).contains(first.value),
           value.unicodeScalars.dropFirst().first?.value == 58 {
            return "logical relative path is absolute"
        }
        let segments = value.split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments {
            if segment.isEmpty { return "logical relative path contains an empty segment" }
            if segment == ".." { return "logical relative path contains a parent segment" }
        }
        return nil
    }

    static func issue(rootRaw: String, relativePath: String) -> String? {
        if let relative = relativeIssue(relativePath) { return relative }
        if (rootRaw == "codexUserPresetSlot" || rootRaw == "codexProjectPresetSlot") && relativePath.range(of: #"^[0-9]$"#, options: .regularExpression) == nil {
            return "Codex preset slot path must be a single digit 0-9"
        }
        return nil
    }

    static func targetGroupIssue(_ value: String) -> String? {
        if value.isEmpty || value.count > 200 { return "invalid targetGroupId" }
        if value.contains("\0") || value.contains("/") || value.contains("\\") || value.contains("..") {
            return "targetGroupId must not contain a path"
        }
        return nil
    }
}

func utf8ByteLength(_ value: String) -> Int {
    value.utf8.count
}

func matches(_ value: String, pattern: String) -> Bool {
    value.range(of: pattern, options: .regularExpression) != nil
}
