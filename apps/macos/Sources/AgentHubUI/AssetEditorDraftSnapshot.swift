import AgentHubContract
import AgentHubCore
import Foundation

/// Stable local session identity survives creation of the remote Asset. The
/// byte snapshot is deliberately not Swift String/JSONValue equality, which
/// treats canonically equivalent Unicode spellings as equal.
public struct AssetEditorTransitionSnapshot: Equatable, Sendable {
    public let sessionID: UUID
    public let version: UInt64
    public let inputBytes: Data
}

enum DraftInputBytes {
    static func text(_ value: String) -> Data { Data(value.utf8) }

    static func content(_ value: JSONValue?) -> Data {
        var result = Data()
        append(value, to: &result)
        return result
    }

    static func files(_ files: [SkillPackageFile]) -> Data {
        var result = Data()
        for file in files {
            append(file.relativePath, to: &result)
            append(file.text, to: &result)
            append(file.mediaType, to: &result)
            result.append(file.executable ? 1 : 0)
        }
        return result
    }

    static func append(_ value: String, to data: inout Data) {
        let bytes = Data(value.utf8)
        data.append(contentsOf: String(bytes.count).utf8)
        data.append(0)
        data.append(bytes)
    }

    private static func append(_ value: JSONValue?, to data: inout Data) {
        guard let value else { data.append(0); return }
        switch value {
        case .null: data.append(1)
        case let .bool(value): data.append(value ? 2 : 3)
        case let .string(value): data.append(4); append(value, to: &data)
        case let .number(value): data.append(5); append(String(value.bitPattern), to: &data)
        case let .array(values):
            data.append(6)
            append(String(values.count), to: &data)
            for value in values { append(value, to: &data) }
        case let .object(values):
            data.append(7)
            append(String(values.count), to: &data)
            for key in values.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
                append(key, to: &data)
                append(values[key], to: &data)
            }
        }
    }
}
