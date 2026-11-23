import Foundation

struct AnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }
    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

extension Decoder {
    func rejectUnknownKeys(_ allowed: Set<String>) throws {
        let container = try self.container(keyedBy: AnyCodingKey.self)
        for key in container.allKeys where !allowed.contains(key.stringValue) {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: "unknown key \(key.stringValue)"))
        }
    }
}

extension KeyedDecodingContainer {

    func decodeRequired<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        guard contains(key) else {
            throw DecodingError.keyNotFound(key, DecodingError.Context(codingPath: codingPath, debugDescription: "missing \(key.stringValue)"))
        }
        return try decode(type, forKey: key)
    }

    func decodeRequiredNullable<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        guard contains(key) else {
            throw DecodingError.keyNotFound(key, DecodingError.Context(codingPath: codingPath, debugDescription: "missing \(key.stringValue)"))
        }
        if try decodeNil(forKey: key) { return nil }
        return try decode(type, forKey: key)
    }

    func decodePreserved<Known: RawRepresentable>(
        _ type: Known.Type,
        forKey key: Key,
        strict: Bool
    ) throws -> PreservedValue<Known> where Known.RawValue == String {
        let raw = try decodeRequired(String.self, forKey: key)
        if let known = Known(rawValue: raw) { return .known(known) }
        if strict {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "unknown enum \(raw)")
        }
        return .unknown(raw)
    }

    func decodeRequiredNullablePreserved<Known: RawRepresentable>(
        _ type: Known.Type,
        forKey key: Key,
        strict: Bool
    ) throws -> PreservedValue<Known>? where Known.RawValue == String {
        guard contains(key) else {
            throw DecodingError.keyNotFound(key, DecodingError.Context(codingPath: codingPath, debugDescription: "missing \(key.stringValue)"))
        }
        if try decodeNil(forKey: key) { return nil }
        return try decodePreserved(type, forKey: key, strict: strict)
    }

    func decodePreservedArray<Known: RawRepresentable>(
        _ type: Known.Type,
        forKey key: Key,
        strict: Bool
    ) throws -> [PreservedValue<Known>] where Known.RawValue == String {
        var nested = try nestedUnkeyedContainer(forKey: key)
        var values: [PreservedValue<Known>] = []
        while !nested.isAtEnd {
            let raw = try nested.decode(String.self)
            if let known = Known(rawValue: raw) {
                values.append(.known(known))
            } else if strict {
                throw DecodingError.dataCorrupted(.init(codingPath: nested.codingPath, debugDescription: "unknown enum \(raw)"))
            } else {
                values.append(.unknown(raw))
            }
        }
        return values
    }

    func decodeRequiredNullablePreservedArray<Known: RawRepresentable>(
        _ type: Known.Type,
        forKey key: Key,
        strict: Bool
    ) throws -> [PreservedValue<Known>]? where Known.RawValue == String {
        guard contains(key) else {
            throw DecodingError.keyNotFound(key, DecodingError.Context(codingPath: codingPath, debugDescription: "missing \(key.stringValue)"))
        }
        if try decodeNil(forKey: key) { return nil }
        return try decodePreservedArray(type, forKey: key, strict: strict)
    }
}

extension KeyedEncodingContainer {
    mutating func encodeNullable<T: Encodable>(_ value: T?, forKey key: Key) throws {
        if let value {
            try encode(value, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }

    mutating func encodePreserved<Known: RawRepresentable>(_ value: PreservedValue<Known>, forKey key: Key) throws where Known.RawValue == String {
        try encode(value.raw, forKey: key)
    }

    mutating func encodeNullablePreserved<Known: RawRepresentable>(_ value: PreservedValue<Known>?, forKey key: Key) throws where Known.RawValue == String {
        if let value {
            try encode(value.raw, forKey: key)
        } else {
            try encodeNil(forKey: key)
        }
    }
}

func corrupt(_ message: String) -> DecodingError {
    DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: message))
}
