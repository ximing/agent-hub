import Darwin
import Foundation

/// Durable, non-secret install intent. Asset bytes, credentials and scan results are never stored here.
public struct InstallationIntent: Codable, Sendable, Equatable {
    public var id: String
    public var service: String
    public var accountID: String
    public var deviceID: String
    public var assetID: String
    public var assetName: String
    public var slug: String
    public var product: LocalAgentProduct
    public var projectPath: String?
    public var automaticUpdates: Bool
    public var pinnedRevisionID: String
    public var projectID: String?
    public var localInstanceID: String
    public var deviceProjectID: String?
    public var mappingGeneration: String
    public var profileID: String
    public var bindingID: String?
    public var createKey: String
    public var installationID: String?
    public var subscriptionUncertain: Bool
    public var pendingReceipt: InstallationPendingReceipt?
    public var homePath: String?
    public var configurationPath: String?

    public var scope: String { projectPath == nil ? "user" : "project" }

    public init(id: String, service: String, accountID: String, deviceID: String, assetID: String, assetName: String,
                slug: String, product: LocalAgentProduct, projectPath: String?, automaticUpdates: Bool, pinnedRevisionID: String,
                projectID: String?, localInstanceID: String, deviceProjectID: String?, mappingGeneration: String, profileID: String,
                bindingID: String?, createKey: String, installationID: String?, subscriptionUncertain: Bool,
                pendingReceipt: InstallationPendingReceipt?, homePath: String? = nil, configurationPath: String? = nil) {
        self.id = id
        self.service = service
        self.accountID = accountID
        self.deviceID = deviceID
        self.assetID = assetID
        self.assetName = assetName
        self.slug = slug
        self.product = product
        self.projectPath = projectPath
        self.automaticUpdates = automaticUpdates
        self.pinnedRevisionID = pinnedRevisionID
        self.projectID = projectID
        self.localInstanceID = localInstanceID
        self.deviceProjectID = deviceProjectID
        self.mappingGeneration = mappingGeneration
        self.profileID = profileID
        self.bindingID = bindingID
        self.createKey = createKey
        self.installationID = installationID
        self.subscriptionUncertain = subscriptionUncertain
        self.pendingReceipt = pendingReceipt
        self.homePath = homePath
        self.configurationPath = configurationPath
    }
}

public struct InstallationPendingReceipt: Codable, Sendable, Equatable {
    public var id: String
    public var planID: String
    public var operationID: String
    public var attemptID: String
    public var groupID: String
    public var ownerSetDigest: String
    public var outputDigest: String
    public var appliedAt: String
    public var fileHashes: [String: String]
    public var logicalRoot: String
    public var slug: String

    public init(id: String, planID: String, operationID: String, attemptID: String, groupID: String, ownerSetDigest: String,
                outputDigest: String, appliedAt: String, fileHashes: [String: String], logicalRoot: String, slug: String) {
        self.id = id
        self.planID = planID
        self.operationID = operationID
        self.attemptID = attemptID
        self.groupID = groupID
        self.ownerSetDigest = ownerSetDigest
        self.outputDigest = outputDigest
        self.appliedAt = appliedAt
        self.fileHashes = fileHashes
        self.logicalRoot = logicalRoot
        self.slug = slug
    }
}

/// Offer identity only. Package bytes stay in the immutable revision.
public struct InvocationRepairReview: Sendable, Equatable, Codable {
    public let service: String
    public let accountID: String
    public let assetID: String
    public let baseHeadID: String

    public init(service: String, accountID: String, assetID: String, baseHeadID: String) {
        self.service = service
        self.accountID = accountID
        self.assetID = assetID
        self.baseHeadID = baseHeadID
    }
}

/// Mutation identity and progress. No package bytes, signed URLs or credentials.
public struct InvocationRepairPublication: Codable, Sendable, Equatable {
    public var service: String
    public var accountID: String
    public var assetID: String
    public var baseHeadID: String
    public var archiveDigest: String
    public var finalizeKey: String
    public var uploadID: String?
    public var jobID: String?
    public var revisionID: String?
    public var terminalFailure: Bool
    public var putConfirmed: Bool

    public init(service: String, accountID: String, assetID: String, baseHeadID: String, archiveDigest: String,
                finalizeKey: String, uploadID: String? = nil, jobID: String? = nil, revisionID: String? = nil,
                terminalFailure: Bool = false, putConfirmed: Bool = false) {
        self.service = service
        self.accountID = accountID
        self.assetID = assetID
        self.baseHeadID = baseHeadID
        self.archiveDigest = archiveDigest
        self.finalizeKey = finalizeKey
        self.uploadID = uploadID
        self.jobID = jobID
        self.revisionID = revisionID
        self.terminalFailure = terminalFailure
        self.putConfirmed = putConfirmed
    }
}

/// OS file lock around one ledger. The lock is not held across the network.
enum HostedLedger {
    static let byteLimit = 16_777_216

    static func read<T: Decodable>(directory: URL, name: String, lockName: String) throws -> [T] {
        let root: ManagedDirectory
        do {
            root = try ManagedDirectory(url: directory, create: false)
        } catch ManagedInstallationError.missingTarget {
            return []
        }
        try protect(root)
        let lock = try HostedFileLock(root: root, name: lockName)
        defer { lock.release() }
        return try decode(root, name: name)
    }

    static func update<T: Codable>(directory: URL, name: String, lockName: String, _ body: (inout [T]) throws -> Void) throws {
        let root = try ManagedDirectory(url: directory, create: true)
        try protect(root)
        let lock = try HostedFileLock(root: root, name: lockName)
        defer { lock.release() }
        var values: [T] = try decode(root, name: name)
        try body(&values)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try root.write(name, data: try encoder.encode(values))
    }

    /// Writes a new regular file. An existing path, including a symlink, is refused.
    static func createExclusive(directory: URL, name: String, data: Data) throws {
        guard !name.contains("/"), name != ".", name != ".." else { throw ManagedInstallationError.invalidAuthorization }
        let root = try ManagedDirectory(url: directory, create: true)
        try protect(root)
        let lock = try HostedFileLock(root: root, name: ".hosted-review.lock")
        defer { lock.release() }
        if try root.read(name, limit: byteLimit) != nil { throw HostedReviewFileExists(name: name) }
        try root.write(name, data: data)
    }

    private static func decode<T: Decodable>(_ root: ManagedDirectory, name: String) throws -> [T] {
        guard let data = try root.read(name, limit: byteLimit) else { return [] }
        do {
            return try JSONDecoder().decode([T].self, from: data)
        } catch {
            throw ManagedInstallationError.corruptState
        }
    }

    private static func protect(_ root: ManagedDirectory) throws {
        guard fchmod(root.fd, 0o700) == 0 else { throw ManagedInstallationError.io("protect workflow directory") }
    }
}

final class HostedFileLock {
    private var fd: Int32 = -1

    init(root: ManagedDirectory, name: String) throws {
        fd = openat(root.fd, name, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ManagedInstallationError.io("open workflow lock") }
        var stamp = stat()
        guard fstat(fd, &stamp) == 0, posixKind(stamp.st_mode) == "file", stamp.st_uid == geteuid(), stamp.st_nlink == 1 else {
            close(fd)
            fd = -1
            throw ManagedInstallationError.invalidAuthorization
        }
        guard fchmod(fd, 0o600) == 0 else {
            close(fd)
            fd = -1
            throw ManagedInstallationError.io("protect workflow lock")
        }
        while true {
            if flock(fd, LOCK_EX) == 0 { break }
            if errno == EINTR { continue }
            close(fd)
            fd = -1
            throw ManagedInstallationError.io("lock workflow")
        }
    }

    func release() {
        if fd >= 0 {
            _ = flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }
    }

    deinit { release() }
}

public struct HostedReviewFileExists: Error, Equatable, Sendable {
    public var name: String
    public init(name: String) { self.name = name }
}

public actor InstallationWorkflowStore {
    public let directory: URL
    private let fileName = "installation-workflows.json"
    private let lockName = ".installation-workflows.lock"

    public init(directory: URL) { self.directory = directory }

    public func intents(service: String, accountID: String, deviceID: String) throws -> [InstallationIntent] {
        try HostedLedger.read(directory: directory, name: fileName, lockName: lockName).filter {
            $0.service == service && $0.accountID == accountID && $0.deviceID == deviceID
        }
    }

    public func save(_ intent: InstallationIntent) throws {
        try HostedLedger.update(directory: directory, name: fileName, lockName: lockName) { (values: inout [InstallationIntent]) in
            values.removeAll { $0.id == intent.id }
            values.append(intent)
        }
    }
}

public actor InvocationRepairStore {
    public let directory: URL
    private let fileName = "skill-invocation-repairs.json"
    private let lockName = ".skill-invocation-repairs.lock"

    public init(directory: URL) { self.directory = directory }

    public func publication(for review: InvocationRepairReview) throws -> InvocationRepairPublication? {
        try HostedLedger.read(directory: directory, name: fileName, lockName: lockName).first {
            $0.service == review.service && $0.accountID == review.accountID && $0.assetID == review.assetID && $0.baseHeadID == review.baseHeadID
        }
    }

    public func save(_ value: InvocationRepairPublication) throws {
        try HostedLedger.update(directory: directory, name: fileName, lockName: lockName) { (values: inout [InvocationRepairPublication]) in
            values.removeAll {
                $0.service == value.service && $0.accountID == value.accountID && $0.assetID == value.assetID && $0.baseHeadID == value.baseHeadID
            }
            values.append(value)
        }
    }
}
