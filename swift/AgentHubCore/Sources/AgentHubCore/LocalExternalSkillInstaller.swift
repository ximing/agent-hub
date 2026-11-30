import AgentHubContract
import Foundation

public struct LocalExternalSkillInstallRequest: Sendable {
    public let identity: ManagedInstallationIdentity
    public let pluginID: String
    public let externalID: String
    public let externalName: String
    public let hubAssetID: String?
    public let upstreamVersion: String?
    public let title: String
    public let sourceDirectory: URL
    public let authorization: ManagedInstallationAuthorization
    public let existingInstallationID: String?
    public let automaticUpdates: Bool
    public let access: LocalInstallationAccess?
    public let replacePolicy: ManagedSkillReplacePolicy
    public init(identity: ManagedInstallationIdentity = .localOnly, pluginID: String, externalID: String,
                externalName: String, hubAssetID: String? = nil, upstreamVersion: String? = nil, title: String,
                sourceDirectory: URL, authorization: ManagedInstallationAuthorization,
                existingInstallationID: String? = nil, automaticUpdates: Bool = true, access: LocalInstallationAccess? = nil,
                replacePolicy: ManagedSkillReplacePolicy = .preserveUnmanaged) {
        self.identity = identity; self.pluginID = pluginID; self.externalID = externalID; self.externalName = externalName
        self.hubAssetID = hubAssetID; self.upstreamVersion = upstreamVersion; self.title = title; self.sourceDirectory = sourceDirectory
        self.authorization = authorization; self.existingInstallationID = existingInstallationID
        self.automaticUpdates = automaticUpdates; self.access = access; self.replacePolicy = replacePolicy
    }
}

/// Plugin payloads never become server deployment plans. This local entry point
/// validates a Skill package, then uses the same ownership and commit engine.
public actor LocalExternalSkillInstaller {
    public nonisolated let stateDirectory: URL
    private let engine: ManagedDirectoryCommitEngine
    public init(stateDirectory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.stateDirectory = stateDirectory; engine = ManagedDirectoryCommitEngine(stateDirectory: stateDirectory, now: now)
    }
    init(stateDirectory: URL, hooks: ManagedInstallerHooks) {
        self.stateDirectory = stateDirectory; engine = ManagedDirectoryCommitEngine(stateDirectory: stateDirectory, hooks: hooks)
    }
    public func apply(_ request: LocalExternalSkillInstallRequest) async throws -> ManagedInstallationRecord {
        try Task.checkCancellation()
        try validateManagedIdentity(request.identity)
        guard PluginManifestValidator.validID(request.pluginID), !request.externalID.isEmpty, request.externalID.utf8.count <= 256,
              !request.externalName.isEmpty, request.externalName.utf8.count <= 256,
              request.hubAssetID == nil || Id.isValid(request.hubAssetID!),
              request.upstreamVersion == nil || request.upstreamVersion!.utf8.count <= 128 else { throw ManagedInstallationError.invalidIdentity }
        _ = try ManagedDirectory(url: request.sourceDirectory, create: false)
        let package = try ExternalSkillPackageReader.read(url: request.sourceDirectory)
        guard let markdown = package.file("SKILL.md"), let markdownText = markdown.text else { throw SkillIntakeError.missingSkillMarkdown }
        let frontmatter = SkillFrontmatterParser.parse(markdownText)
        guard frontmatter.issues.isEmpty, let slug = frontmatter.name, PluginManifestValidator.validID(slug) else { throw SkillIntakeError.frontmatterInvalid("name must be a lowercase skill slug") }
        guard frontmatter.description?.isEmpty == false else { throw SkillIntakeError.emptyDescription }
        var bytes: [String: Data] = [:]
        for file in package.files {
            guard !file.relativePath.split(separator: "/").contains(".filebackend") else { throw ManagedInstallationError.unsupportedPayload }
            bytes[file.relativePath] = file.data
        }
        // Freeze intake bytes before acquiring installation authority. The source
        // URL is never reopened while committing to an Agent directory.
        let hashes = bytes.mapValues(ContentDigest.bytes)
        let digest = ContentDigest.treeHashes(hashes)
        var input = ManagedDirectoryRequest(external: request, slug: slug, digest: digest,
            executablePaths: Set(package.files.filter(\.executable).map(\.relativePath)))
        let preflight = try await engine.preflight(authorization: request.authorization, slug: slug, identity: request.identity,
            existingInstallationID: request.existingInstallationID, access: request.access, replacePolicy: request.replacePolicy)
        if input.existingInstallationID == nil { input.existingInstallationID = preflight.recoveredInstallationID }
        return try await engine.commit(input, bytes: bytes, hashes: hashes)
    }
    public func status(record: ManagedInstallationRecord) async -> ManagedInstallationStatus { await engine.status(record: record) }
    public func recover(identity: ManagedInstallationIdentity = .localOnly, authorization: ManagedInstallationAuthorization,
                        access: LocalInstallationAccess? = nil) async throws -> [ManagedInstallationRecord] {
        try await engine.recover(identity: identity, authorization: authorization, access: access)
    }
    public func uninstall(id: String, identity: ManagedInstallationIdentity = .localOnly,
                          authorization: ManagedInstallationAuthorization, access: LocalInstallationAccess? = nil) async throws {
        try await engine.uninstallExternal(id: id, identity: identity, authorization: authorization, access: access)
    }
    public func migrateOwnedEntries() async throws {
        try await ManagedInstallationStore(directory: stateDirectory).migrateOwnedEntries()
    }
}

/// Internal immutable commit authority. Callers can obtain one only after the
/// Hub verifier or local Skill intake has checked its respective input.
struct ManagedDirectoryRequest: Sendable {
    let identity: ManagedInstallationIdentity
    let assetID: String
    let assetName: String
    let slug: String
    let bindingID: String?
    let revisionID: String
    let automaticUpdates: Bool
    let authorization: ManagedInstallationAuthorization
    var existingInstallationID: String?
    let access: LocalInstallationAccess?
    let outputDigest: String
    let planID: String
    let operationID: String
    let attemptID: String
    let ownerSetDigest: String
    let targetGroupID: String
    let receiptPending: Bool
    let origin: ManagedInstallationOrigin
    let executablePaths: Set<String>
    let replacePolicy: ManagedSkillReplacePolicy
    init(checkout record: ManagedInstallationRecord, revisionID: String, authorization: ManagedInstallationAuthorization,
         digest: String, executablePaths: Set<String>, access: LocalInstallationAccess?) {
        identity = record.identity; assetID = record.assetID; assetName = record.assetName; slug = record.slug
        bindingID = nil; self.revisionID = revisionID; automaticUpdates = record.automaticUpdates
        self.authorization = authorization; existingInstallationID = record.id; self.access = access; outputDigest = digest
        planID = ""; operationID = ""; attemptID = ""; ownerSetDigest = ""; targetGroupID = ""; receiptPending = false
        origin = .hubCheckout; self.executablePaths = executablePaths; replacePolicy = .preserveUnmanaged
    }
    init(_ request: ManagedInstallationRequest) {
        identity = request.identity; assetID = request.assetID; assetName = request.assetName; slug = request.slug
        bindingID = request.bindingID; revisionID = request.revisionID; automaticUpdates = request.automaticUpdates
        authorization = request.authorization; existingInstallationID = request.existingInstallationID; access = request.access
        outputDigest = request.payload.expectation.outputDigest.raw; planID = request.plan.id.raw
        operationID = request.payload.expectation.operationID.raw
        if case .accepted(let id, _) = request.begin { attemptID = id } else { attemptID = "" }
        ownerSetDigest = request.plan.ownerSetDigest.raw; targetGroupID = request.plan.targetGroupId; receiptPending = true
        origin = .hubRevision(assetID: assetID, revisionID: revisionID, bindingID: bindingID, planID: planID,
            operationID: operationID, attemptID: attemptID, ownerSetDigest: ownerSetDigest, targetGroupID: targetGroupID)
        executablePaths = []
        replacePolicy = request.replacePolicy
    }
    init(external request: LocalExternalSkillInstallRequest, slug: String, digest: String, executablePaths: Set<String>) {
        identity = request.identity
        assetID = managedLocalUUID("external-skill\n\(request.pluginID)\n\(request.externalID)")
        assetName = request.title; self.slug = slug; bindingID = nil; revisionID = managedLocalUUID(digest)
        automaticUpdates = request.automaticUpdates; authorization = request.authorization
        existingInstallationID = request.existingInstallationID; access = request.access; outputDigest = digest
        planID = ""; operationID = ""; attemptID = ""; ownerSetDigest = ""; targetGroupID = ""; receiptPending = false
        origin = .externalPlugin(pluginID: request.pluginID, externalID: request.externalID, externalName: request.externalName,
            hubAssetID: request.hubAssetID, upstreamVersion: request.upstreamVersion, contentDigest: digest)
        self.executablePaths = executablePaths
        replacePolicy = request.replacePolicy
    }
}

private func managedLocalUUID(_ text: String) -> String {
    var hex = Array(ContentDigest.text(text).prefix(32))
    hex[12] = "4"; hex[16] = "8"
    return [String(hex[0..<8]), String(hex[8..<12]), String(hex[12..<16]), String(hex[16..<20]), String(hex[20..<32])].joined(separator: "-")
}
