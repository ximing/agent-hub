import AgentHubContract
import Darwin
import Foundation

/// Non-sensitive, service-scoped account choice. Implementations never receive PATs or passwords.
@MainActor
public protocol AccountSelectionStore: AnyObject {
    func lastAccountID(service: String) throws -> String?
    func isAutomaticRestoreDisabled(_ key: CredentialKey) throws -> Bool
    func didSignIn(_ key: CredentialKey) throws
    func disableAutomaticRestore(_ key: CredentialKey) throws
    func needsCredentialBackendLogin(service: String) throws -> Bool
}

public extension AccountSelectionStore {
    func needsCredentialBackendLogin(service: String) throws -> Bool { false }
}

/// In-process selection for tests and callers that do not share a file with another process.
@MainActor
public final class MemoryAccountSelectionStore: AccountSelectionStore {
    private var selected: [String: String] = [:]
    private var disabled: Set<CredentialKey> = []

    public init() {}

    public func lastAccountID(service: String) -> String? { selected[service] }

    public func isAutomaticRestoreDisabled(_ key: CredentialKey) -> Bool { disabled.contains(key) }

    public func didSignIn(_ key: CredentialKey) {
        selected[key.service] = key.accountID
        disabled.remove(key)
    }

    public func disableAutomaticRestore(_ key: CredentialKey) {
        selected[key.service] = nil
        disabled.insert(key)
    }
}

/// `cli/accounts.json`, schema 1. A missing file is an empty selection and does not create a directory.
/// Corrupt JSON, secrets, symlinks, loose permissions, and oversize files fail closed.
@MainActor
public final class FileAccountSelectionStore: AccountSelectionStore {
    public static let schemaVersion = 1
    private let file: URL

    public init(file: URL) {
        self.file = file
    }

    public func lastAccountID(service: String) throws -> String? {
        try load().services[service]?.lastAccountID
    }

    public func isAutomaticRestoreDisabled(_ key: CredentialKey) throws -> Bool {
        try load().services[key.service]?.disabledAccountIDs.contains(key.accountID) ?? false
    }

    public func didSignIn(_ key: CredentialKey) throws {
        try mutate { selection in
            var record = selection.services[key.service] ?? AccountRecord()
            record.lastAccountID = key.accountID
            record.disabledAccountIDs.removeAll { $0 == key.accountID }
            selection.services[key.service] = record
        }
    }

    public func disableAutomaticRestore(_ key: CredentialKey) throws {
        try mutate { selection in
            var record = selection.services[key.service] ?? AccountRecord()
            if record.lastAccountID == key.accountID { record.lastAccountID = nil }
            if !record.disabledAccountIDs.contains(key.accountID) {
                record.disabledAccountIDs.append(key.accountID)
                record.disabledAccountIDs.sort()
            }
            selection.services[key.service] = record
        }
    }

    private func mutate(_ body: (inout AccountSelection) throws -> Void) throws {
        let directory = file.deletingLastPathComponent()
        try CLIStateFile.ensurePrivateDirectory(directory)
        let lock = try CLIStateLock.acquire(directory: directory)
        defer { lock.release() }
        var selection = try Self.decode(try CLIStateFile.read(file))
        try body(&selection)
        try CLIStateFile.writeUnlocked(try Self.encode(selection), to: file)
    }

    private func load() throws -> AccountSelection {
        switch try CLIStateFile.directoryState(file.deletingLastPathComponent()) {
        case .missing:
            return AccountSelection()
        case .ready:
            // A missing file is an empty selection and must not create the lock file.
            guard try CLIStateFile.read(file) != nil else { return AccountSelection() }
            let lock = try CLIStateLock.acquire(directory: file.deletingLastPathComponent())
            defer { lock.release() }
            return try Self.decode(try CLIStateFile.read(file))
        }
    }

    static func decode(_ data: Data?) throws -> AccountSelection {
        guard let data else { return AccountSelection() }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CLIConfigurationError.corrupt
        }
        try CLIConfigurationCodec.rejectSecrets(object)
        for key in object.keys where key != "schemaVersion" && key != "services" {
            throw CLIConfigurationError.unknownField(key)
        }
        guard let schema = integer(object["schemaVersion"]) else { throw CLIConfigurationError.corrupt }
        guard schema == schemaVersion else { throw CLIConfigurationError.unknownSchema(schema) }
        guard let services = object["services"] as? [String: Any] else { throw CLIConfigurationError.corrupt }
        var decoded: [String: AccountRecord] = [:]
        for (service, value) in services {
            _ = try CLIConfigurationCodec.normalizeServiceURL(service)
            guard let record = value as? [String: Any] else { throw CLIConfigurationError.corrupt }
            try CLIConfigurationCodec.rejectSecrets(record)
            for key in record.keys where key != "lastAccountID" && key != "disabledAccountIDs" {
                throw CLIConfigurationError.unknownField(key)
            }
            let last: String?
            if record["lastAccountID"] == nil || record["lastAccountID"] is NSNull {
                last = nil
            } else if let text = record["lastAccountID"] as? String, !text.isEmpty, !text.contains("\0") {
                last = text
            } else {
                throw CLIConfigurationError.corrupt
            }
            var disabled: [String] = []
            if let values = record["disabledAccountIDs"] as? [String] {
                for item in values {
                    if item.isEmpty || item.contains("\0") { throw CLIConfigurationError.corrupt }
                    if !disabled.contains(item) { disabled.append(item) }
                }
            } else if record["disabledAccountIDs"] != nil {
                throw CLIConfigurationError.corrupt
            }
            disabled.sort()
            decoded[service] = AccountRecord(lastAccountID: last, disabledAccountIDs: disabled)
        }
        return AccountSelection(services: decoded)
    }

    static func encode(_ selection: AccountSelection) throws -> Data {
        var services: [String: Any] = [:]
        for (service, record) in selection.services {
            var body: [String: Any] = ["disabledAccountIDs": record.disabledAccountIDs]
            if let last = record.lastAccountID { body["lastAccountID"] = last }
            services[service] = body
        }
        let object: [String: Any] = ["schemaVersion": schemaVersion, "services": services]
        guard JSONSerialization.isValidJSONObject(object) else { throw CLIConfigurationError.corrupt }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let double = number.doubleValue
        guard double >= Double(Int.min), double <= Double(Int.max), double == double.rounded() else { return nil }
        return Int(double)
    }
}

struct AccountSelection: Equatable {
    var services: [String: AccountRecord] = [:]
}

struct AccountRecord: Equatable {
    var lastAccountID: String?
    var disabledAccountIDs: [String] = []
}

/// Reuses the ledger id only when that id is still on `me.devices`. The device name is not identity.
@MainActor
public enum DeviceRegistration {
    public static func resolvedID(
        serviceURL: URL,
        accountID: String,
        devices: [Device],
        name: String,
        repository: LocalInstallationRepository,
        access: LocalInstallationAccess,
        idempotencyKey: String,
        create: (CreateDeviceRequest, String) async throws -> Device
    ) async throws -> (id: String, created: Bool) {
        let existing = try await repository.deviceID(serviceURL: serviceURL.absoluteString, accountID: accountID, access: access)
        if let existing, devices.contains(where: { $0.id.raw == existing }) {
            return (existing, false)
        }
        let created = try await create(CreateDeviceRequest(name: String(name.prefix(200))), idempotencyKey)
        try await repository.record(
            serviceURL: serviceURL.absoluteString,
            accountID: accountID,
            deviceID: created.id.raw,
            access: access
        )
        return (created.id.raw, true)
    }
}
