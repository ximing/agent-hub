import AgentHubContract
import FileBackend
import Foundation

public extension ManagedInstallationRecord {
    /// Reconstruct only locally selected native locations. Server plans cannot select these overrides.
    func authorization() throws -> ManagedInstallationAuthorization {
        try ManagedInstallationAuthorization(home: homeDirectory, product: product, projectDirectory: projectDirectory,
            configurationRoot: configurationRoot,
            useNativeGlobalDirectory: origin == .hubCheckout && projectDirectory == nil && rootURL.path == configurationRoot.appendingPathComponent("skills").path)
    }
    var checkoutAlias: URL {
        homeDirectory.appendingPathComponent(".agent-hub/skills/\(identity.accountID)/\(slug)")
    }
}

/// Explicit adoption of existing links to verified Hub Skill packages. This does not fabricate server plans or receipts.
public actor HubCheckoutInstaller {
    public let stateDirectory: URL
    private let engine: ManagedDirectoryCommitEngine
    public init(stateDirectory: URL) {
        self.stateDirectory = stateDirectory
        engine = ManagedDirectoryCommitEngine(stateDirectory: stateDirectory)
    }

    public func adopt(identity: ManagedInstallationIdentity, asset: Asset, revision: Revision,
                      authorization: ManagedInstallationAuthorization) async throws -> ManagedInstallationRecord {
        let input = try checkedPackage(identity: identity, asset: asset, revision: revision)
        let files = ManagedRecordFiles(directory: stateDirectory), lock = try files.lock()
        defer { lock.release() }
        var body = try files.load()
        guard body.pending.allSatisfy({ $0.phase == "abandoned" }), (body.removals ?? []).isEmpty else { throw ManagedInstallationError.recoveryRequired }
        if let record = body.records.first(where: { $0.rootURL == authorization.rootURL && $0.slug == asset.slug }) {
            guard record.identity == identity, record.assetID == asset.id.raw, record.origin == .hubCheckout else { throw ManagedInstallationError.ownershipMismatch }
            guard await engine.status(record: record) == .intact else { throw ManagedInstallationError.modifiedTarget }
            return record
        }
        let agent = try ManagedDirectory(url: authorization.rootURL, create: false)
        let backend = try AnchoredRoot.open(url: agent.url)
        let node = try backend.symlinkNode(relativePath: asset.slug)
        let resolved = authorization.rootURL.appendingPathComponent(asset.slug).resolvingSymlinksInPath()
        let central = centralSkillsRoot(authorization.home)
        let alias = central.appendingPathComponent("\(identity.accountID)/\(asset.slug)")
        let address = hubSkillAddress(serviceURL: identity.serviceURL, accountID: identity.accountID, assetID: asset.id.raw, channel: .follow)
        let allowed = [alias.path, central.appendingPathComponent("local/\(asset.slug)").path, address.directory(home: authorization.home).path]
        guard allowed.contains(node.target), resolved.path.hasPrefix(central.path + "/") else { throw ManagedInstallationError.invalidAuthorization }
        let sourceRoot = try ManagedDirectory(url: resolved.deletingLastPathComponent(), create: false)
        let current = try managedTree(anchor: sourceRoot, relative: resolved.lastPathComponent)
        guard current.hashes == input.hashes else { throw ManagedInstallationError.modifiedTarget }
        // Materialize verified bytes through the regular checkout publisher before adopting any link.
        _ = try LocalSkillCheckoutStore(home: authorization.home).apply(accountID: identity.accountID, assetID: asset.id.raw,
            slug: asset.slug, revisionID: revision.id.raw, files: input.files, serviceURL: identity.serviceURL)
        let skills = try CentralSkillRoot(home: authorization.home)
        defer { skills.release() }
        let installed = try managedTree(anchor: skills.directory, relative: address.key)
        guard installed.hashes == input.hashes else { throw ManagedInstallationError.modifiedTarget }
        let target = address.directory(home: authorization.home)
        let entry = try ensureEntrySymlink(backend: backend, slug: asset.slug, target: target.path, owned: node.identity)
        var record = ManagedInstallationRecord(id: UUID().uuidString, identity: identity, assetID: asset.id.raw,
            assetName: asset.title, slug: asset.slug, bindingID: nil, revisionID: revision.id.raw, automaticUpdates: true,
            product: authorization.product, scope: authorization.scope, homeDirectory: authorization.home,
            projectDirectory: authorization.projectDirectory, configurationRoot: authorization.configurationRoot,
            rootURL: authorization.rootURL, entityURL: authorization.rootURL.appendingPathComponent(asset.slug),
            logicalRoot: authorization.logicalRoot, outputDigest: ContentDigest.treeHashes(input.hashes), fileHashes: installed.hashes,
            filesystemIdentity: installed.identity, fileIdentities: installed.identities, updatedAt: Date(),
            planID: "", operationID: "", attemptID: "", ownerSetDigest: "", targetGroupID: "", receiptPending: false)
        record.origin = .hubCheckout
        record.centralEntityKey = address.key; record.centralEntityURL = target
        record.entryIdentity = entry; record.linkTarget = target.path; record.contentChannel = "follow"
        try validateManagedRecord(record)
        let origin = CentralSkillOrigin(kind: "hub", serviceURL: identity.serviceURL, accountID: identity.accountID,
            assetID: asset.id.raw, pluginID: nil, externalID: nil)
        do {
            try noteInstalled(skills: skills, address: address, origin: origin, slug: asset.slug,
                digest: record.outputDigest, installationID: record.id, migrationSourceID: nil)
            body.records.append(record)
            try files.save(body)
        } catch {
            // The old checkout is retained, so rollback never has to reconstruct user bytes.
            _ = try? backend.replaceSymlink(relativePath: asset.slug, expected: entry, target: node.target)
            throw error
        }
        return record
    }

    public func update(record: ManagedInstallationRecord, asset: Asset, revision: Revision,
                       access: LocalInstallationAccess? = nil) async throws -> ManagedInstallationRecord {
        guard record.origin == .hubCheckout, record.automaticUpdates, record.assetID == asset.id.raw,
              record.slug == asset.slug else { throw ManagedInstallationError.ownershipMismatch }
        let input = try checkedPackage(identity: record.identity, asset: asset, revision: revision)
        return try await engine.commit(ManagedDirectoryRequest(checkout: record, revisionID: revision.id.raw,
            authorization: record.authorization(), digest: ContentDigest.treeHashes(input.hashes),
            executablePaths: Set(input.files.filter(\.executable).map(\.relativePath)), access: access),
            bytes: input.bytes, hashes: input.hashes)
    }

    private func checkedPackage(identity: ManagedInstallationIdentity, asset: Asset, revision: Revision) throws
        -> (files: [LocalSkillCheckoutFile], bytes: [String: Data], hashes: [String: String]) {
        try validateManagedIdentity(identity)
        guard identity != .localOnly, revision.assetId == asset.id, asset.kind == .known(.skill),
              case .skill(let content) = revision.content, managedSlug(asset.slug), !content.files.isEmpty else { throw ManagedInstallationError.unsupportedPayload }
        let files = content.files.map { LocalSkillCheckoutFile(relativePath: $0.relativePath, text: $0.text, executable: $0.executable) }
        var bytes: [String: Data] = [:]
        guard content.files.count <= 500, !content.requiredSemantics.toolAuthorization,
              !content.requiredSemantics.subAgent, !content.requiredSemantics.dynamicPreprocess else { throw ManagedInstallationError.unsupportedPayload }
        guard content.requiredSemantics.invocation.raw == "modelSelectable" else { throw ManagedInstallationError.unsupportedPayload }
        var total = 0
        for file in content.files {
            guard !unsafeRelative(file.relativePath), !file.relativePath.split(separator: "/").contains(".filebackend"),
                  let text = file.text, bytes[file.relativePath] == nil else { throw ManagedInstallationError.unsupportedPayload }
            let data = Data(text.utf8)
            total += data.count
            guard data.count == file.byteLength, ContentDigest.bytes(data) == file.digest.raw,
                  data.count <= 2_097_152, total <= 20_971_520 else { throw ManagedInstallationError.unsupportedPayload }
            bytes[file.relativePath] = data
        }
        guard let markdown = bytes["SKILL.md"], let text = String(data: markdown, encoding: .utf8) else { throw SkillIntakeError.missingSkillMarkdown }
        let parsed = SkillFrontmatterParser.parse(text)
        guard parsed.issues.isEmpty, parsed.name == asset.slug, parsed.description?.isEmpty == false else { throw ManagedInstallationError.invalidSlug }
        guard parsed.disableModelInvocation != true else { throw ManagedInstallationError.unsupportedPayload }
        return (files, bytes, bytes.mapValues(ContentDigest.bytes))
    }
}
