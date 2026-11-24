public import AgentHubContract
public import FileBackend
import Darwin
import Foundation

/// Product `apply` does not write. It has no payload.
/// `applyIfOpen` writes only when every operation maps to an open profile and begin was accepted.
/// Command, prompt, and rule profiles stay closed. Skill packages, Claude links, and the Antigravity manifest merge stay on this path.
public struct DeploymentCore: Sendable {
    private let store: LocalStateStore
    private let ownership: OwnershipStore
    public let stateDirectory: URL
    private let diagnostics: any DiagnosticSink

    public init(stateDirectory: URL, diagnostics: any DiagnosticSink = OSLogDiagnosticSink()) {
        self.stateDirectory = stateDirectory
        self.store = LocalStateStore(directory: stateDirectory)
        self.ownership = OwnershipStore(directory: stateDirectory)
        self.diagnostics = diagnostics
    }

    public func apply(plan: DeploymentPlan, context: DeploymentContext) -> DeploymentOutcome {
        let start = ContinuousClock.now
        recordDeployment(.started, action: .apply, context: context)
        let notes = [CompilerGate.productRefusal] + CompilerGate.notes(for: plan)
        let result = outcome(
            status: "refused",
            code: "PRECONDITION_FAILED",
            message: notes.joined(separator: " ")
        )
        recordDeployment(.refused, action: .apply, context: context,
                         code: .server(.PRECONDITION_FAILED), start: start)
        return result
    }

    /// Same refusal as `apply` when the gate is closed. An open profile uses the fixture write path.
    public func applyIfOpen(
        plan: DeploymentPlan,
        context: DeploymentContext,
        payloads: [FixturePayload]
    ) async throws -> DeploymentOutcome {
        guard CompilerGate.allows(plan: plan) else {
            return apply(plan: plan, context: context)
        }
        return try await applyFixture(plan: plan, context: context, payloads: payloads)
    }

    public func ownershipBaselines() throws -> [OwnershipBaseline] {
        let (problem, items) = try ownership.baselines()
        if let problem {
            throw DeploymentPathError.io(problem)
        }
        return items
    }

    public func applyFixture(
        plan: DeploymentPlan,
        context: DeploymentContext,
        payloads: [FixturePayload]
    ) async throws -> DeploymentOutcome {
        let start = ContinuousClock.now
        recordDeployment(.started, action: .fixtureApply, context: context)
        do {
            let result = try await applyFixtureWithoutDiagnostics(plan: plan, context: context, payloads: payloads)
            recordDeployment(DiagnosticPhase(rawValue: result.status) ?? .unknown,
                             action: .fixtureApply, context: context,
                             code: result.code.map(DiagnosticErrorCode.localOrServerCode), start: start)
            return result
        } catch {
            let code = DiagnosticErrorCode.classify(error)
            recordDeployment(code == .canceled ? .canceled : .failed,
                             action: .fixtureApply, context: context, code: code, start: start)
            throw error
        }
    }

    private func applyFixtureWithoutDiagnostics(
        plan: DeploymentPlan,
        context: DeploymentContext,
        payloads: [FixturePayload]
    ) async throws -> DeploymentOutcome {
        if let refused = preflight(plan: plan, context: context, payloads: payloads) {
            return refused
        }
        let lock: DeploymentLock
        do {
            lock = try DeploymentLock.acquire(directory: stateDirectory)
        } catch DeploymentLockError.busy {
            return outcome(status: "refused", code: "PRECONDITION_FAILED", message: "deployment lock is held; no file was written")
        } catch {
            throw error
        }
        defer { lock.release() }

        let manifest: InstallManifest
        switch try await store.readManifest() {
        case let .recoveryRequired(reason):
            return outcome(
                status: "recoveryRequired",
                code: "RECOVERY_REQUIRED",
                message: "install manifest is \(reason.rawValue); not inferring ownership or deleting files"
            )
        case let .ready(loaded):
            if duplicateEntries(loaded) {
                return outcome(
                    status: "recoveryRequired",
                    code: "RECOVERY_REQUIRED",
                    message: "install manifest has ambiguous entries; not guessing which record to delete"
                )
            }
            manifest = loaded
        }
        switch try await store.readJournal() {
        case let .recoveryRequired(reason):
            return outcome(
                status: "recoveryRequired",
                code: "RECOVERY_REQUIRED",
                message: "journal is \(reason.rawValue); not starting a new write"
            )
        case .ready:
            break
        }
        do {
            let digest = try RootIdentity.hex(layout: context.layout)
            if digest != plan.rootIdentityDigest.raw {
                return outcome(status: "refused", code: "ROOT_IDENTITY_CHANGED", message: "root identity changed inside the lock; no file was written")
            }
        } catch let error as DeploymentPathError {
            return pathOutcome(error)
        } catch {
            return outcome(status: "refused", code: "IO", message: "root identity check failed: \(error)")
        }

        guard case let .accepted(attemptId, _) = context.begin else {
            return outcome(status: "refused", code: "STALE_PLAN", message: "begin was not accepted")
        }
        var journal: LocalJournal
        if case let .ready(loaded) = try await store.readJournal() {
            journal = loaded
        } else {
            return outcome(status: "recoveryRequired", code: "RECOVERY_REQUIRED", message: "journal disappeared")
        }
        journal.records.append(
            JournalRecord(id: attemptId, phase: "applying", planId: plan.id.raw, generation: plan.localMappingGeneration.raw)
        )
        try await store.writeJournal(journal)
        recordDeployment(.applying, action: .fixtureApply, context: context)

        return try await execute(plan: plan, context: context, payloads: payloads, manifest: manifest, attemptId: attemptId)
    }

    public func recover(layout: DiscoveryLayout, logicalRoot: LogicalRoot) async throws -> [RecoveryAction] {
        let start = ContinuousClock.now
        diagnostics.record(DiagnosticEvent(category: .recovery, action: .recover, phase: .started))
        do {
            let actions = try await recoverWithoutDiagnostics(layout: layout, logicalRoot: logicalRoot)
            for action in actions {
                let phase: DiagnosticPhase
                let code: DiagnosticErrorCode?
                switch action.result {
                case .committed: phase = .succeeded; code = nil
                case .stopped: phase = .interrupted; code = .interrupted
                case .conflict(let backendCode, _, _, _):
                    phase = .conflict; code = .localOrServerCode(backendCode.rawValue)
                case .recoveryRequired: phase = .recoveryRequired; code = .server(.RECOVERY_REQUIRED)
                case .disabled: phase = .refused; code = .disabled
                }
                diagnostics.record(DiagnosticEvent(
                    category: .recovery, action: .recover, phase: phase, errorCode: code,
                    elapsedMilliseconds: DiagnosticEvent.elapsedMilliseconds(since: start), attemptId: action.attemptID
                ))
            }
            if actions.isEmpty {
                diagnostics.record(DiagnosticEvent(
                    category: .recovery, action: .recover, phase: .succeeded,
                    elapsedMilliseconds: DiagnosticEvent.elapsedMilliseconds(since: start)
                ))
            }
            return actions
        } catch {
            let code = DiagnosticErrorCode.classify(error)
            diagnostics.record(DiagnosticEvent(
                category: .recovery, action: .recover, phase: code == .canceled ? .canceled : .failed,
                errorCode: code, elapsedMilliseconds: DiagnosticEvent.elapsedMilliseconds(since: start)
            ))
            throw error
        }
    }

    private func recoverWithoutDiagnostics(layout: DiscoveryLayout, logicalRoot: LogicalRoot) async throws -> [RecoveryAction] {
        let lock = try DeploymentLock.acquire(directory: stateDirectory)
        defer { lock.release() }
        let url = layout.anchorDirectory(for: logicalRoot)
        try RealAgentGuard.check(url)
        let root = try AnchoredRoot.open(url: url)
        let actions = try root.recover()
        let pending = try ownership.pending()
        for action in actions {
            guard case .committed = action.result else { continue }
            guard let item = pending.first(where: { $0.fileBackendAttemptId == action.attemptID }) else { continue }
            guard case let .ready(loaded) = try await store.readManifest() else { continue }
            var manifest = loaded
            if duplicateEntries(manifest) { continue }
            upsert(&manifest, record(from: item))
            try await store.writeManifest(manifest)
            try ownership.removePending(action.attemptID)
            try ownership.markPreimageCommitted(attemptId: action.attemptID)
        }
        return actions
    }

    private func recordDeployment(
        _ phase: DiagnosticPhase, action: DiagnosticAction, context: DeploymentContext,
        code: DiagnosticErrorCode? = nil, start: ContinuousClock.Instant? = nil
    ) {
        let attemptId: String?
        if case .accepted(let id, _) = context.begin { attemptId = id } else { attemptId = nil }
        diagnostics.record(DiagnosticEvent(
            category: .deploy, action: action, phase: phase, errorCode: code,
            elapsedMilliseconds: start.map { DiagnosticEvent.elapsedMilliseconds(since: $0) }, attemptId: attemptId
        ))
    }

    public func reapCommittedPreimages(
        layout: DiscoveryLayout,
        logicalRoots: [LogicalRoot],
        ttl: TimeInterval,
        now: Date
    ) async throws -> [String] {
        let lock = try DeploymentLock.acquire(directory: stateDirectory)
        defer { lock.release() }
        var removed: [String] = []
        for rootName in logicalRoots {
            let url = layout.anchorDirectory(for: rootName)
            try RealAgentGuard.check(url)
            var info = stat()
            let rc = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
                guard let pointer else { return -1 }
                return Darwin.lstat(pointer, &info)
            }
            if rc != 0 { continue }
            if posixKind(info.st_mode) != "directory" { continue }
            let root = try AnchoredRoot.open(url: url)
            let report = try root.reap(ttl: ttl, now: now)
            removed.append(contentsOf: report.removed)
        }
        removed.append(contentsOf: try ownership.reapPreimages(ttl: ttl, now: now))
        return removed
    }

    private func execute(
        plan: DeploymentPlan,
        context: DeploymentContext,
        payloads: [FixturePayload],
        manifest: InstallManifest,
        attemptId: String
    ) async throws -> DeploymentOutcome {
        var manifest = manifest
        var written: [String] = []
        var owners: [String] = []
        var preserved: [String] = []
        var staged: [String] = []
        var management: String?
        var discovery: String?
        var source: String?
        var runtime: String?
        var detail = ""
        for operation in plan.operations {
            let payload = payloads.first { $0.operationId == operation.id.raw }
            let result = try await perform(
                operation,
                payload: payload,
                plan: plan,
                context: context,
                manifest: &manifest,
                attemptId: attemptId
            )
            written.append(contentsOf: result.filesWritten)
            owners.append(contentsOf: result.ownerIdsAdvanced)
            preserved.append(contentsOf: result.preservedRelativePaths)
            staged.append(contentsOf: result.stagedRelativePaths)
            if let value = result.managementState { management = value }
            if let value = result.discoveryState { discovery = value }
            if let value = result.discoverySource { source = value }
            if let value = result.runtimeState { runtime = value }
            if !result.message.isEmpty { detail = result.message }
            if result.stop {
                let partial = !written.isEmpty
                let status: String
                if result.interrupted {
                    status = "interrupted"
                } else if result.recovery {
                    status = partial ? "partiallyApplied" : "recoveryRequired"
                } else if result.conflict {
                    status = partial ? "partiallyApplied" : "conflict"
                } else {
                    status = partial ? "partiallyApplied" : "refused"
                }
                var message = result.message
                if partial && status == "partiallyApplied" {
                    message += " 部分成功。多文件不是原子事务。"
                }
                return outcome(
                    status: status,
                    code: result.code,
                    message: message,
                    filesWritten: written,
                    ownerIdsAdvanced: owners,
                    managementState: management,
                    discoveryState: discovery,
                    discoverySource: source,
                    runtimeState: runtime,
                    preserved: preserved,
                    staged: staged
                )
            }
        }
        if case let .ready(loaded) = try await store.readJournal() {
            var journal = loaded
            journal.records.append(
                JournalRecord(id: attemptId, phase: "filesApplied", planId: plan.id.raw, generation: plan.localMappingGeneration.raw)
            )
            try await store.writeJournal(journal)
        }
        var message = "Fixture file mechanism only. No profile is deployable. runtimeState stays notVerified."
        if !detail.isEmpty {
            message += " " + detail
        }
        return outcome(
            status: "filesApplied",
            code: nil,
            message: message,
            filesWritten: written,
            ownerIdsAdvanced: owners,
            managementState: management ?? "bound",
            discoveryState: discovery ?? "expectedVisible",
            discoverySource: source,
            runtimeState: runtime ?? "notVerified",
            preserved: preserved,
            staged: staged
        )
    }

    private func preflight(plan: DeploymentPlan, context: DeploymentContext, payloads: [FixturePayload]) -> DeploymentOutcome? {
        if context.pendingCompilation {
            return outcome(status: "refused", code: "PENDING_COMPILATION", message: "compilation is not finished; the previous package was not replaced")
        }
        if let delta = context.blockedCapabilityDelta {
            return outcome(status: "refused", code: "PRECONDITION_FAILED", message: "capability delta is outside the accepted binding: \(delta). No file was written.")
        }
        if !plan.diagnostics.isEmpty {
            let diagnostic = plan.diagnostics[0]
            return outcome(
                status: "refused",
                code: diagnostic.code,
                message: "\(diagnostic.message) Same bytes are not enough. No file was written."
            )
        }
        if context.requireStrictIsolation {
            for operation in plan.operations {
                if case let .known(root) = operation.logicalPath.root, sharedRoot(root) {
                    return outcome(
                        status: "refused",
                        code: "TARGET_ISOLATION_UNSUPPORTED",
                        message: "shared skill layout cannot promise this client is invisible. No file was written and no compatibility switch was changed."
                    )
                }
            }
        }
        if let expiry = HubTime.date(plan.expiresAt.raw) {
            if context.now >= expiry {
                return outcome(status: "refused", code: "STALE_PLAN", message: "plan is expired; expiry is not permission to continue")
            }
        } else {
            return outcome(status: "refused", code: "PRECONDITION_FAILED", message: "plan expiry is not a timestamp")
        }
        let members = plan.ownerSet.map {
            OwnerSetCanonical.Member(
                ownerId: $0.ownerId.raw,
                generation: $0.generation.raw,
                resolvedRevisionId: $0.resolvedRevisionId.raw,
                digest: $0.digest.raw,
                semantics: $0.semantics
            )
        }
        if OwnerSetCanonical.hex(members) != plan.ownerSetDigest.raw {
            return outcome(status: "refused", code: "PRECONDITION_FAILED", message: "ownerSetDigest does not match the owner set")
        }
        if let current = context.currentOwnerSetDigest, current != plan.ownerSetDigest.raw {
            return outcome(status: "refused", code: "STALE_PLAN", message: "owner set changed after the plan was frozen")
        }
        if let mapping = context.currentLocalMappingGeneration, mapping != plan.localMappingGeneration.raw {
            return outcome(status: "refused", code: "STALE_PLAN", message: "local mapping generation changed")
        }
        let digests = Set(plan.ownerSet.map(\.digest.raw))
        let semantics = Set(plan.ownerSet.map(\.semantics))
        if digests.count != 1 || semantics.count != 1 {
            return outcome(
                status: "conflict",
                code: "TARGET_PATH_CONFLICT",
                message: "固定版本与跟随版本内容不一致。未写入，原文件保留。"
            )
        }
        var seenOutput: [String: String] = [:]
        for operation in plan.operations {
            let key = operation.logicalPath.root.raw + "\n" + operation.logicalPath.relativePath
            let digest = operation.outputDigest?.raw ?? ""
            if let previous = seenOutput[key], previous != digest {
                return outcome(status: "conflict", code: "TARGET_PATH_CONFLICT", message: "同一路径的输出不一致。未写入，原文件保留。")
            }
            seenOutput[key] = digest
            if unsafeRelative(operation.logicalPath.relativePath) {
                return outcome(status: "refused", code: "PRECONDITION_FAILED", message: "operation path escapes the logical root")
            }
            if let reason = forbidden(operation, payloads: payloads) {
                return outcome(status: "refused", code: "PRECONDITION_FAILED", message: reason)
            }
        }
        switch context.begin {
        case let .stalePlan(message):
            return outcome(status: "refused", code: "STALE_PLAN", message: message)
        case let .preconditionFailed(message):
            return outcome(status: "refused", code: "PRECONDITION_FAILED", message: message)
        case let .accepted(attemptId, startBefore):
            if attemptId.isEmpty {
                return outcome(status: "refused", code: "PRECONDITION_FAILED", message: "begin attempt id is empty")
            }
            if context.now >= startBefore {
                return outcome(status: "refused", code: "STALE_PLAN", message: "begin credential expired before the first write")
            }
        }
        do {
            let digest = try RootIdentity.hex(layout: context.layout)
            if digest != plan.rootIdentityDigest.raw {
                return outcome(status: "refused", code: "ROOT_IDENTITY_CHANGED", message: "root identity does not match the plan")
            }
        } catch let error as DeploymentPathError {
            return pathOutcome(error)
        } catch {
            return outcome(status: "refused", code: "IO", message: "root identity check failed: \(error)")
        }
        for operation in plan.operations {
            if let reason = payloadDigestMismatch(operation, payloads: payloads, layout: context.layout) {
                return outcome(status: "refused", code: "PRECONDITION_FAILED", message: reason)
            }
        }
        return nil
    }

    private struct Step {
        var stop = false
        var interrupted = false
        var conflict = false
        var recovery = false
        var code: String?
        var message = ""
        var filesWritten: [String] = []
        var ownerIdsAdvanced: [String] = []
        var managementState: String?
        var discoveryState: String?
        var discoverySource: String?
        var runtimeState: String?
        var preservedRelativePaths: [String] = []
        var stagedRelativePaths: [String] = []
    }

    private func perform(
        _ operation: PlanOperation,
        payload: FixturePayload?,
        plan: DeploymentPlan,
        context: DeploymentContext,
        manifest: inout InstallManifest,
        attemptId: String
    ) async throws -> Step {
        guard case let .known(root) = operation.logicalPath.root else {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "unknown logical root \(operation.logicalPath.root.raw)")
        }
        guard case let .known(kind) = operation.kind else {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "unknown operation \(operation.kind.raw)")
        }
        let opened: AnchoredRoot
        do {
            guard let anchor = try openAnchor(root, context: context) else {
                return step(stop: true, code: "disabled", message: "automatic replace is disabled; no file was written and FileManager overwrite was not used")
            }
            opened = anchor
        } catch let error as DeploymentPathError {
            let mapped = pathOutcome(error)
            return step(stop: true, code: mapped.code, message: mapped.message)
        } catch let error as FileBackendError {
            return mapBackend(error)
        } catch {
            return step(stop: true, code: "IO", message: "open anchor failed: \(error)")
        }
        if !opened.capabilities.enableAutomaticReplace {
            return step(stop: true, code: "disabled", message: "enableAutomaticReplace is false; stopped without FileManager overwrite")
        }
        switch kind {
        case .upsertManagedFile:
            return try await upsertFile(operation, root: opened, logical: root, payload: payload, plan: plan, context: context, manifest: &manifest, attemptId: attemptId)
        case .replaceManagedDirectory:
            return try await replaceDirectory(operation, root: opened, logical: root, payload: payload, plan: plan, context: context, manifest: &manifest, attemptId: attemptId)
        case .upsertCodexPresetKeys:
            return try await upsertPreset(operation, root: opened, logical: root, payload: payload, plan: plan, context: context, manifest: &manifest, attemptId: attemptId)
        case .createSkillSymlink:
            return try await createLink(operation, logical: root, plan: plan, context: context, manifest: &manifest)
        case .removeSkillSymlink:
            return try await removeLink(operation, logical: root, plan: plan, context: context, manifest: &manifest)
        case .addAntigravityManifestEntry:
            return try await addManifest(operation, root: opened, logical: root, payload: payload, plan: plan, context: context, manifest: &manifest, attemptId: attemptId)
        case .removeAntigravityManifestEntry:
            return try await removeManifest(operation, root: opened, logical: root, plan: plan, context: context, manifest: &manifest, attemptId: attemptId)
        case .removeManagedTarget, .restoreBaseline:
            return try await removeOrRestore(operation, root: opened, logical: root, plan: plan, context: context, manifest: &manifest, attemptId: attemptId, restoreOnly: kind == .restoreBaseline)
        }
    }

    private func upsertFile(
        _ operation: PlanOperation,
        root: AnchoredRoot,
        logical: LogicalRoot,
        payload: FixturePayload?,
        plan: DeploymentPlan,
        context: DeploymentContext,
        manifest: inout InstallManifest,
        attemptId: String
    ) async throws -> Step {
        guard let bytes = singleFile(payload) else {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "managed file payload is missing")
        }
        let relative = operation.logicalPath.relativePath
        let output = operation.outputDigest?.raw ?? ""
        if try root.exists(relativePath: relative) {
            let identity = try root.fileIdentity(relativePath: relative)
            if identity.linkCount > 1 {
                return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "hard link alias is not taken over")
            }
            let live = try root.read(relativePath: relative)
            let owned = manifestOwns(manifest, logical: logical, relative: relative, owners: operation.ownerIds.map(\.raw))
            if ContentDigest.bytes(live) == output && owned {
                try await advance(
                    manifest: &manifest,
                    plan: plan,
                    logical: logical,
                    relative: relative,
                    digest: output,
                    owners: operation.ownerIds.map(\.raw),
                    source: logical.rawValue
                )
                return step(message: "already at the desired digest; file was not rewritten", owners: operation.ownerIds.map(\.raw), management: "bound", discovery: "expectedVisible", source: logical.rawValue, runtime: "notVerified")
            }
            guard case let .known(existing) = operation.expectedExistingState.kind, existing == .file else {
                return step(stop: true, code: "PRECONDITION_FAILED", message: "未授权接管。同名相同内容也不取得删除权。原文件保留。")
            }
            if !owned && !context.adoptExisting {
                return step(stop: true, code: "PRECONDITION_FAILED", message: "未授权接管。同名相同内容也不取得删除权。原文件保留。")
            }
            if identity.kind != ObjectKind.file {
                return step(stop: true, conflict: true, code: "EXTERNAL_WRITE_CONFLICT", message: "target is not a regular file and was left in place")
            }
            if !identityMatches(operation.expectedExistingState, identity) {
                return step(stop: true, conflict: true, code: "EXTERNAL_WRITE_CONFLICT", message: "target identity changed and was left in place")
            }
            if let expected = operation.expectedExistingState.digest?.raw, ContentDigest.bytes(live) != expected {
                return step(stop: true, conflict: true, code: "EXTERNAL_WRITE_CONFLICT", message: "target bytes changed before replace and were left in place")
            }
            return try await replaceFile(
                root: root,
                relative: relative,
                newBytes: bytes,
                expected: ExpectedFile(sha256: ContentDigest.bytes(live), identity: identity),
                logical: logical,
                plan: plan,
                operation: operation,
                context: context,
                manifest: &manifest,
                attemptId: attemptId,
                source: logical.rawValue
            )
        }
        guard case let .known(existing) = operation.expectedExistingState.kind, existing == .absent else {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "expected a file but the path is absent")
        }
        let baseline = newBaseline(
            logical: logical,
            relative: relative,
            present: false,
            filePresent: false,
            owners: operation.ownerIds.map(\.raw),
            digest: output,
            now: context.now
        )
        switch try ownership.insertBaseline(baseline) {
        case .ambiguous:
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "ambiguous baseline; file was not created")
        case let .recoveryRequired(why):
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: why)
        case .none, .one:
            break
        }
        do {
            _ = try root.createFile(relativePath: relative, bytes: bytes)
        } catch let error as FileBackendError {
            return mapBackend(error)
        }
        try await advance(manifest: &manifest, plan: plan, logical: logical, relative: relative, digest: output, owners: operation.ownerIds.map(\.raw), source: logical.rawValue)
        return step(message: "created managed file", files: [pathLabel(logical, relative)], owners: operation.ownerIds.map(\.raw), management: "bound", discovery: "expectedVisible", source: logical.rawValue, runtime: "notVerified")
    }

    private func replaceDirectory(
        _ operation: PlanOperation,
        root: AnchoredRoot,
        logical: LogicalRoot,
        payload: FixturePayload?,
        plan: DeploymentPlan,
        context: DeploymentContext,
        manifest: inout InstallManifest,
        attemptId: String
    ) async throws -> Step {
        guard let files = payload?.files, !files.isEmpty else {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "directory payload is empty")
        }
        for key in files.keys where unsafeRelative(key) {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "directory payload path escapes the package")
        }
        let relative = operation.logicalPath.relativePath
        if try root.exists(relativePath: relative) == false {
            guard case let .known(kind) = operation.expectedExistingState.kind, kind == .absent else {
                return step(stop: true, code: "PRECONDITION_FAILED", message: "expected a directory but it is absent")
            }
            let baseline = newBaseline(logical: logical, relative: relative, present: false, filePresent: false, owners: operation.ownerIds.map(\.raw), digest: operation.outputDigest?.raw ?? "", now: context.now)
            _ = try ownership.insertBaseline(baseline)
            for name in files.keys.sorted() {
                do {
                    _ = try root.createFile(relativePath: relative + "/" + name, bytes: files[name] ?? Data())
                } catch let error as FileBackendError {
                    var failed = mapBackend(error)
                    failed.filesWritten = [pathLabel(logical, relative)]
                    return failed
                }
            }
            try await advance(manifest: &manifest, plan: plan, logical: logical, relative: relative, digest: operation.outputDigest?.raw ?? "", owners: operation.ownerIds.map(\.raw), source: sharedSource(logical))
            return step(message: "created managed directory", files: [pathLabel(logical, relative)], owners: operation.ownerIds.map(\.raw), management: "bound", discovery: "expectedVisible", source: sharedSource(logical), runtime: "notVerified")
        }
        let snapshot = try root.snapshotDirectory(relativePath: relative)
        if !identityMatches(operation.expectedExistingState, snapshot.identity) && operation.expectedExistingState.identity != nil {
            return step(stop: true, conflict: true, code: "EXTERNAL_WRITE_CONFLICT", message: "directory identity changed and was left in place")
        }
        if let expected = operation.expectedExistingState.digest?.raw, ContentDigest.treeHashes(snapshot.files) != expected {
            return step(stop: true, conflict: true, code: "EXTERNAL_WRITE_CONFLICT", message: "directory contents changed and were left in place")
        }
        let attempt = try root.stageDirectorySwitch(relativePath: relative, replacementFiles: files, expected: snapshot)
        let pending = pendingUpdate(attempt: attempt.id, logical: logical, relative: relative, digest: operation.outputDigest?.raw ?? "", plan: plan, owners: operation.ownerIds.map(\.raw), source: sharedSource(logical))
        try ownership.addPending(pending)
        let result = try root.commitDirectorySwitch(attempt.id, stopAfter: context.stopAfter ?? .committed)
        return try await mapMutation(result, pending: pending, manifest: &manifest, source: sharedSource(logical), attemptId: attemptId, logical: logical, relative: relative, context: context)
    }

    private func upsertPreset(
        _ operation: PlanOperation,
        root: AnchoredRoot,
        logical: LogicalRoot,
        payload: FixturePayload?,
        plan: DeploymentPlan,
        context: DeploymentContext,
        manifest: inout InstallManifest,
        attemptId: String
    ) async throws -> Step {
        guard let slot = Int(operation.logicalPath.relativePath), (0...9).contains(slot) else {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "preset slot is not a digit 0-9")
        }
        guard let input = payload?.presetInput, let label = payload?.presetLabel else {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "preset input and label are required")
        }
        let relative = "config.toml"
        let existed = try root.exists(relativePath: relative)
        let currentBytes = existed ? try root.read(relativePath: relative) : Data()
        guard let currentText = String(data: currentBytes, encoding: .utf8) else {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "config.toml is not valid UTF-8; no preset keys were written")
        }
        let snapshot: PresetSnapshot
        do {
            snapshot = try PresetEditor.snapshot(text: currentText, slot: slot)
        } catch PresetEditError.ambiguous {
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "preset keys are ambiguous; config.toml was not rewritten")
        } catch {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "preset value is not a quoted string; config.toml was not rewritten")
        }
        let keysPresent = snapshot.inputPresent || snapshot.labelPresent
        let owned = manifestOwns(manifest, logical: logical, relative: operation.logicalPath.relativePath, owners: operation.ownerIds.map(\.raw))
        if keysPresent && !owned && !context.adoptExisting {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "未授权接管。同名相同内容也不取得删除权。config.toml 未改。")
        }
        if keysPresent, case let .known(kind) = operation.expectedExistingState.kind, kind == .absent {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "slot keys already exist; refusing to take them over")
        }
        if keysPresent, let expected = operation.expectedExistingState.digest?.raw {
            let current = ContentDigest.preset(input: snapshot.input ?? "", label: snapshot.label ?? "")
            if current != expected {
                return step(stop: true, conflict: true, code: "TARGET_PATH_CONFLICT", message: "preset keys differ from the frozen expectation; config.toml was left in place")
            }
        }
        if existed, let identity = try? root.fileIdentity(relativePath: relative), operation.expectedExistingState.identity != nil {
            if !identityMatches(operation.expectedExistingState, identity) {
                return step(stop: true, conflict: true, code: "EXTERNAL_WRITE_CONFLICT", message: "config.toml identity changed and was left in place")
            }
        }
        let slotPath = operation.logicalPath.relativePath
        let baseline = OwnershipBaseline(
            baselineId: UUID().uuidString,
            logicalRoot: logical.rawValue,
            relativePath: slotPath,
            originallyPresent: keysPresent,
            fileOriginallyPresent: existed,
            originalInputPresent: snapshot.inputPresent,
            originalLabelPresent: snapshot.labelPresent,
            originalInput: snapshot.input,
            originalLabel: snapshot.label,
            tableExisted: snapshot.tableExisted,
            originalFileSHA256: existed ? ContentDigest.text(currentText) : nil,
            ownerIds: operation.ownerIds.map(\.raw),
            digest: ContentDigest.preset(input: snapshot.input ?? "", label: snapshot.label ?? ""),
            createdAt: iso(context.now)
        )
        switch try ownership.insertBaseline(baseline) {
        case .ambiguous:
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "ambiguous preset baseline; config.toml was not rewritten")
        case let .recoveryRequired(why):
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: why)
        case .none, .one:
            break
        }
        let updated: String
        do {
            updated = try PresetEditor.update(text: currentText, slot: slot, input: input, label: label)
        } catch PresetEditError.ambiguous {
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "preset edit became ambiguous")
        } catch {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "preset edit failed before write")
        }
        let bytes = Data(updated.utf8)
        if !existed {
            do {
                _ = try root.createFile(relativePath: relative, bytes: bytes)
            } catch let error as FileBackendError {
                return mapBackend(error)
            }
            try await advance(manifest: &manifest, plan: plan, logical: logical, relative: slotPath, digest: operation.outputDigest?.raw ?? "", owners: operation.ownerIds.map(\.raw), source: logical.rawValue)
            return step(message: "created preset keys", files: [pathLabel(logical, slotPath)], owners: operation.ownerIds.map(\.raw), management: "bound", discovery: "expectedVisible", source: logical.rawValue, runtime: "notVerified")
        }
        let identity = try root.fileIdentity(relativePath: relative)
        return try await replaceFile(
            root: root,
            relative: relative,
            newBytes: bytes,
            expected: ExpectedFile(sha256: ContentDigest.bytes(try root.read(relativePath: relative)), identity: identity),
            logical: logical,
            plan: plan,
            operation: operation,
            context: context,
            manifest: &manifest,
            attemptId: attemptId,
            source: logical.rawValue,
            manifestRelative: slotPath
        )
    }

    private func createLink(
        _ operation: PlanOperation,
        logical: LogicalRoot,
        plan: DeploymentPlan,
        context: DeploymentContext,
        manifest: inout InstallManifest
    ) async throws -> Step {
        let slug = operation.logicalPath.relativePath
        if slug.contains("/") {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "skill link must be one package, not the skills directory")
        }
        let userScope = logical == .claudeUserSkillLink
        let package = SkillPaths.packageDirectory(layout: context.layout, userScope: userScope, slug: slug)
        let linkDirectory = context.layout.anchorDirectory(for: logical)
        try ensureDirectory(linkDirectory)
        let target = SkillPaths.relativeLink(fromDirectory: linkDirectory, to: package)
        if target.hasPrefix("/") || target.contains("~") {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "skill link target must stay relative")
        }
        let linkURL = linkDirectory.appendingPathComponent(slug)
        var info = stat()
        let rc = linkURL.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.lstat(pointer, &info)
        }
        if rc == 0 {
            if posixKind(info.st_mode) == "symlink", (try? readSymbolicLink(linkURL)) == target {
                try await advance(manifest: &manifest, plan: plan, logical: logical, relative: slug, digest: ContentDigest.text(target), owners: operation.ownerIds.map(\.raw), source: "skill-symlink")
                return step(message: "skill symlink already matches; package ownership was not merged", owners: operation.ownerIds.map(\.raw), management: "bound", discovery: "expectedVisible", source: "skill-symlink", runtime: "notVerified")
            }
            return step(stop: true, conflict: true, code: "EXTERNAL_WRITE_CONFLICT", message: "skill link path exists and was not overwritten")
        }
        if Darwin.symlink(target, linkURL.path) != 0 {
            if errno == EEXIST {
                return step(stop: true, conflict: true, code: "EXTERNAL_WRITE_CONFLICT", message: "skill link appeared and was not overwritten")
            }
            throw DeploymentPathError.io("symlink failed: \(String(cString: strerror(errno)))")
        }
        try await advance(manifest: &manifest, plan: plan, logical: logical, relative: slug, digest: ContentDigest.text(target), owners: operation.ownerIds.map(\.raw), source: "skill-symlink")
        return step(message: "created a relative skill symlink; the package remains a separate owner", files: [pathLabel(logical, slug)], owners: operation.ownerIds.map(\.raw), management: "bound", discovery: "expectedVisible", source: "skill-symlink", runtime: "notVerified")
    }

    private func removeLink(
        _ operation: PlanOperation,
        logical: LogicalRoot,
        plan: DeploymentPlan,
        context: DeploymentContext,
        manifest: inout InstallManifest
    ) async throws -> Step {
        let slug = operation.logicalPath.relativePath
        if slug.isEmpty || slug.contains("/") || slug == "." {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "refusing to remove the skills directory itself")
        }
        let linkURL = context.layout.anchorDirectory(for: logical).appendingPathComponent(slug)
        var info = stat()
        let rc = linkURL.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.lstat(pointer, &info)
        }
        if rc != 0 {
            removeRecord(&manifest, logical: logical, relative: slug)
            try await store.writeManifest(manifest)
            return step(message: "skill link was already absent", owners: operation.ownerIds.map(\.raw))
        }
        if posixKind(info.st_mode) != "symlink" {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "path is not a skill symlink and was left in place")
        }
        let recovery = stateDirectory.appendingPathComponent("symlink-recovery", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let preserved = recovery.appendingPathComponent("preserved")
        if Darwin.rename(linkURL.path, preserved.path) != 0 {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "could not move the symlink into recovery; it was not unlinked")
        }
        removeRecord(&manifest, logical: logical, relative: slug)
        try await store.writeManifest(manifest)
        let userScope = logical == .claudeUserSkillLink
        let package = SkillPaths.packageDirectory(layout: context.layout, userScope: userScope, slug: slug)
        var packageInfo = stat()
        let packageLeft = Darwin.lstat(package.path, &packageInfo) == 0
        return step(
            message: packageLeft ? "removed the managed symlink only. Remaining source: shared skill package. Not uninstalled." : "removed the managed symlink",
            owners: operation.ownerIds.map(\.raw),
            management: "unbound",
            discovery: packageLeft ? "expectedVisible" : "expectedNotVisible",
            source: packageLeft ? "shared-directory" : "skill-symlink",
            runtime: "notVerified"
        )
    }

    private func addManifest(
        _ operation: PlanOperation,
        root: AnchoredRoot,
        logical: LogicalRoot,
        payload: FixturePayload?,
        plan: DeploymentPlan,
        context: DeploymentContext,
        manifest: inout InstallManifest,
        attemptId: String
    ) async throws -> Step {
        let slug = payload?.manifestSlug ?? operation.logicalPath.relativePath
        if slug.contains("/") || slug.isEmpty {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "manifest entry must name one skill")
        }
        let package = SkillPaths.packageDirectory(layout: context.layout, userScope: true, slug: slug)
        if package.path.contains("~") || !package.path.hasPrefix(context.layout.homeRoot.path) {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "manifest path escaped the supplied home")
        }
        let relative = "skills.json"
        let existed = try root.exists(relativePath: relative)
        let original = existed ? try root.read(relativePath: relative) : nil
        let merged: Data
        do {
            merged = try SkillsManifestEditor.adding(original: original, packagePath: package.path)
        } catch ManifestEditError.ambiguous {
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "manifest entries are ambiguous; skills.json was not edited by index")
        } catch ManifestEditError.alreadyPresent {
            if !context.adoptExisting {
                return step(stop: true, code: "PRECONDITION_FAILED", message: "matching manifest entry is external and was left read-only")
            }
            try await advance(manifest: &manifest, plan: plan, logical: logical, relative: slug, digest: operation.outputDigest?.raw ?? "", owners: operation.ownerIds.map(\.raw), source: "antigravity-manifest-entry")
            return step(message: "adopted an existing manifest entry without rewriting unrelated keys", owners: operation.ownerIds.map(\.raw), management: "bound", discovery: "expectedVisible", source: "antigravity-manifest-entry", runtime: "notVerified")
        } catch {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "skills.json is not an object we can merge")
        }
        let baseline = newBaseline(logical: logical, relative: slug, present: false, filePresent: existed, owners: operation.ownerIds.map(\.raw), digest: ContentDigest.text(package.path), now: context.now)
        switch try ownership.insertBaseline(baseline) {
        case .ambiguous, .recoveryRequired:
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "manifest baseline is ambiguous or damaged")
        case .none, .one:
            break
        }
        if !existed {
            do {
                _ = try root.createFile(relativePath: relative, bytes: merged)
            } catch let error as FileBackendError {
                return mapBackend(error)
            }
        } else {
            let identity = try root.fileIdentity(relativePath: relative)
            let replaced = try await replaceFile(
                root: root,
                relative: relative,
                newBytes: merged,
                expected: ExpectedFile(sha256: ContentDigest.bytes(try root.read(relativePath: relative)), identity: identity),
                logical: logical,
                plan: plan,
                operation: operation,
                context: context,
                manifest: &manifest,
                attemptId: attemptId,
                source: "antigravity-manifest-entry",
                manifestRelative: slug
            )
            return replaced
        }
        try await advance(manifest: &manifest, plan: plan, logical: logical, relative: slug, digest: operation.outputDigest?.raw ?? ContentDigest.text(package.path), owners: operation.ownerIds.map(\.raw), source: "antigravity-manifest-entry")
        return step(message: "added one manifest entry", files: [pathLabel(logical, slug)], owners: operation.ownerIds.map(\.raw), management: "bound", discovery: "expectedVisible", source: "antigravity-manifest-entry", runtime: "notVerified")
    }

    private func removeManifest(
        _ operation: PlanOperation,
        root: AnchoredRoot,
        logical: LogicalRoot,
        plan: DeploymentPlan,
        context: DeploymentContext,
        manifest: inout InstallManifest,
        attemptId: String
    ) async throws -> Step {
        let slug = operation.logicalPath.relativePath
        let package = SkillPaths.packageDirectory(layout: context.layout, userScope: true, slug: slug)
        guard try root.exists(relativePath: "skills.json") else {
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "skills.json is absent; not guessing an entry to delete")
        }
        switch try ownership.lookup(logicalRoot: logical.rawValue, relativePath: slug) {
        case .none:
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "manifest baseline is missing; not deleting an entry by index")
        case .ambiguous:
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "ambiguous manifest baseline")
        case let .recoveryRequired(why):
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: why)
        case .one:
            break
        }
        let original = try root.read(relativePath: "skills.json")
        let merged: Data
        do {
            merged = try SkillsManifestEditor.removing(original: original, packagePath: package.path)
        } catch ManifestEditError.ambiguous {
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "duplicate manifest entries; file left unchanged")
        } catch {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "manifest entry was not removed")
        }
        let identity = try root.fileIdentity(relativePath: "skills.json")
        return try await replaceFile(
            root: root,
            relative: "skills.json",
            newBytes: merged,
            expected: ExpectedFile(sha256: ContentDigest.bytes(original), identity: identity),
            logical: logical,
            plan: plan,
            operation: operation,
            context: context,
            manifest: &manifest,
            attemptId: attemptId,
            source: "antigravity-manifest-entry",
            manifestRelative: slug,
            clearOwners: true
        )
    }

    private func removeOrRestore(
        _ operation: PlanOperation,
        root: AnchoredRoot,
        logical: LogicalRoot,
        plan: DeploymentPlan,
        context: DeploymentContext,
        manifest: inout InstallManifest,
        attemptId: String,
        restoreOnly: Bool
    ) async throws -> Step {
        let relative = operation.logicalPath.relativePath
        guard let record = manifest.entries.first(where: { $0.logicalRoot == logical.rawValue && $0.relativePath == relative }) else {
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "no install record for this target; not deleting by name")
        }
        let removing = Set(operation.ownerIds.map(\.raw))
        let remaining = record.ownerIds.filter { !removing.contains($0) }
        if !remaining.isEmpty && !restoreOnly {
            var updated = record
            updated.ownerIds = remaining
            updated.unboundOwnerIds = Array(Set(record.unboundOwnerIds + removing.sorted())).sorted()
            updated.managementState = "bound"
            updated.discoveryState = "expectedVisible"
            updated.discoverySource = sharedRoot(logical) ? "shared-directory" : record.discoverySource
            updated.runtimeState = "notVerified"
            for owner in removing {
                updated.ownerGenerations[owner] = nil
            }
            upsert(&manifest, updated)
            try await store.writeManifest(manifest)
            let visible = sharedRoot(logical) || packageStillPresent(logical, relative: relative, layout: context.layout)
            return step(
                message: visible ? "已解绑，仍通过共享目录可见" : "unbound",
                owners: Array(removing),
                management: "unbound",
                discovery: visible ? "expectedVisible" : "unknown",
                source: visible ? "shared-directory" : logical.rawValue,
                runtime: "notVerified"
            )
        }
        let baseline: OwnershipBaseline
        switch try ownership.lookup(logicalRoot: logical.rawValue, relativePath: relative) {
        case let .one(found):
            baseline = found
        case .none:
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "baseline is missing; not guessing a restore or delete")
        case .ambiguous:
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "ambiguous baseline; not guessing a restore")
        case let .recoveryRequired(why):
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: why)
        }
        if logical == .codexUserPresetSlot || logical == .codexProjectPresetSlot {
            return try await restorePreset(baseline: baseline, slot: relative, root: root, logical: logical, operation: operation, plan: plan, context: context, manifest: &manifest, attemptId: attemptId)
        }
        let fileRelative = relative
        guard try root.exists(relativePath: fileRelative) else {
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "managed file is absent during revoke; baseline was kept")
        }
        let live = try root.read(relativePath: fileRelative)
        if ContentDigest.bytes(live) != record.contentDigest {
            return step(stop: true, conflict: true, code: "EXTERNAL_WRITE_CONFLICT", message: "managed bytes drifted; baseline was kept and the file was left in place")
        }
        if baseline.fileOriginallyPresent {
            guard let blob = try ownership.readBaselineBlob(id: baseline.baselineId) else {
                return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "original bytes are missing; not inventing a restore")
            }
            let identity = try root.fileIdentity(relativePath: fileRelative)
            let replaced = try await replaceFile(
                root: root,
                relative: fileRelative,
                newBytes: blob,
                expected: ExpectedFile(sha256: ContentDigest.bytes(live), identity: identity),
                logical: logical,
                plan: plan,
                operation: operation,
                context: context,
                manifest: &manifest,
                attemptId: attemptId,
                source: logical.rawValue,
                manifestRelative: relative,
                clearOwners: true
            )
            if !replaced.stop {
                _ = try ownership.releaseBaseline(logicalRoot: logical.rawValue, relativePath: relative)
                ownership.deleteBaselineBlob(id: baseline.baselineId)
            }
            return replaced
        }
        let identity = try root.fileIdentity(relativePath: fileRelative)
        let attempt = try root.stageDelete(relativePath: fileRelative, expected: ExpectedFile(sha256: ContentDigest.bytes(live), identity: identity))
        let result = try root.commitDelete(attempt.id, stopAfter: context.stopAfter ?? .committed)
        switch result {
        case .committed(_, let preserved):
            removeRecord(&manifest, logical: logical, relative: relative)
            try await store.writeManifest(manifest)
            _ = try ownership.releaseBaseline(logicalRoot: logical.rawValue, relativePath: relative)
            return step(
                message: "deleted the managed file after capturing it in recovery",
                owners: operation.ownerIds.map(\.raw),
                preserved: preserved.map { [$0.relativePath] } ?? []
            )
        case let .stopped(phase, preserved, _):
            return step(stop: true, interrupted: true, code: "INTERRUPTED", message: "delete stopped at \(phase.rawValue)", preserved: preserved.map { [$0.relativePath] } ?? [])
        case let .conflict(code, preserved, staged, _):
            return step(stop: true, conflict: true, code: code.rawValue, message: "delete captured a conflicting object and did not unlink it", preserved: preserved.map { [$0.relativePath] } ?? [], staged: staged.map { [$0.relativePath] } ?? [])
        case .disabled:
            return step(stop: true, code: "disabled", message: "delete stopped because automatic replace is disabled")
        case let .recoveryRequired(message):
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: message)
        }
    }

    private func restorePreset(
        baseline: OwnershipBaseline,
        slot: String,
        root: AnchoredRoot,
        logical: LogicalRoot,
        operation: PlanOperation,
        plan: DeploymentPlan,
        context: DeploymentContext,
        manifest: inout InstallManifest,
        attemptId: String
    ) async throws -> Step {
        guard let slotNumber = Int(slot) else {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "preset slot is invalid")
        }
        guard try root.exists(relativePath: "config.toml") else {
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "config.toml is absent; baseline was kept")
        }
        guard let current = String(data: try root.read(relativePath: "config.toml"), encoding: .utf8) else {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "config.toml is not valid UTF-8; baseline was kept")
        }
        let restored: String
        do {
            restored = try PresetEditor.restore(text: current, slot: slotNumber, baseline: baseline)
        } catch PresetEditError.ambiguous {
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: "preset restore is ambiguous; baseline was kept")
        } catch {
            return step(stop: true, code: "PRECONDITION_FAILED", message: "preset restore failed before write")
        }
        let identity = try root.fileIdentity(relativePath: "config.toml")
        let bytes = Data(restored.utf8)
        let replaced = try await replaceFile(
            root: root,
            relative: "config.toml",
            newBytes: bytes,
            expected: ExpectedFile(sha256: ContentDigest.bytes(Data(current.utf8)), identity: identity),
            logical: logical,
            plan: plan,
            operation: operation,
            context: context,
            manifest: &manifest,
            attemptId: attemptId,
            source: logical.rawValue,
            manifestRelative: slot,
            clearOwners: true
        )
        if !replaced.stop {
            _ = try ownership.releaseBaseline(logicalRoot: logical.rawValue, relativePath: slot)
        }
        return replaced
    }

    private func replaceFile(
        root: AnchoredRoot,
        relative: String,
        newBytes: Data,
        expected: ExpectedFile,
        logical: LogicalRoot,
        plan: DeploymentPlan,
        operation: PlanOperation,
        context: DeploymentContext,
        manifest: inout InstallManifest,
        attemptId: String,
        source: String,
        manifestRelative: String? = nil,
        clearOwners: Bool = false
    ) async throws -> Step {
        let recordRelative = manifestRelative ?? relative
        let attempt: Attempt
        do {
            attempt = try root.stageReplace(relativePath: relative, newBytes: newBytes, expected: expected)
        } catch let error as FileBackendError {
            return mapBackend(error)
        }
        let digest = clearOwners ? ContentDigest.bytes(newBytes) : (operation.outputDigest?.raw ?? ContentDigest.bytes(newBytes))
        let pending = pendingUpdate(
            attempt: attempt.id,
            logical: logical,
            relative: recordRelative,
            digest: digest,
            plan: plan,
            owners: clearOwners ? [] : operation.ownerIds.map(\.raw),
            source: source
        )
        if !clearOwners {
            try ownership.addPending(pending)
        }
        try ownership.addPreimage(
            TransactionPreimageRecord(
                preimageId: UUID().uuidString,
                attemptId: attempt.id,
                logicalRoot: logical.rawValue,
                relativePath: recordRelative,
                phase: "staged",
                digest: expected.sha256,
                capturedAt: iso(context.now),
                committed: false
            )
        )
        let result: MutationResult
        do {
            result = try root.commitReplace(attempt.id, stopAfter: context.stopAfter ?? .committed)
        } catch let error as FileBackendError {
            return mapBackend(error)
        }
        if clearOwners, case .committed = result {
            removeRecord(&manifest, logical: logical, relative: recordRelative)
            try await store.writeManifest(manifest)
            try ownership.markPreimageCommitted(attemptId: attempt.id)
            let paths = captured(result)
            return step(message: "restored or removed managed content through FileBackend", owners: operation.ownerIds.map(\.raw), preserved: paths.preserved, staged: paths.staged)
        }
        return try await mapMutation(result, pending: pending, manifest: &manifest, source: source, attemptId: attemptId, logical: logical, relative: recordRelative, context: context)
    }

    private func mapMutation(
        _ result: MutationResult,
        pending: PendingManifestUpdate,
        manifest: inout InstallManifest,
        source: String,
        attemptId: String,
        logical: LogicalRoot,
        relative: String,
        context: DeploymentContext
    ) async throws -> Step {
        switch result {
        case .committed:
            upsert(&manifest, record(from: pending))
            try await store.writeManifest(manifest)
            try ownership.removePending(pending.fileBackendAttemptId)
            try ownership.markPreimageCommitted(attemptId: pending.fileBackendAttemptId)
            let paths = captured(result)
            return step(
                message: "replaced through FileBackend",
                files: [pathLabel(logical, relative)],
                owners: pending.ownerIds,
                management: "bound",
                discovery: "expectedVisible",
                source: source,
                runtime: "notVerified",
                preserved: paths.preserved,
                staged: paths.staged
            )
        case let .stopped(phase, preserved, staged):
            return step(
                stop: true,
                interrupted: true,
                code: "INTERRUPTED",
                message: "journal stopped at \(phase.rawValue)",
                preserved: preserved.map { [$0.relativePath] } ?? [],
                staged: staged.map { [$0.relativePath] } ?? []
            )
        case let .conflict(code, preserved, staged, _):
            return step(
                stop: true,
                conflict: true,
                code: code.rawValue,
                message: "conflict kept both versions; the third version was not overwritten",
                preserved: preserved.map { [$0.relativePath] } ?? [],
                staged: staged.map { [$0.relativePath] } ?? []
            )
        case .disabled:
            return step(stop: true, code: "disabled", message: "automatic replace is disabled")
        case let .recoveryRequired(message):
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: message)
        }
    }

    private func captured(_ result: MutationResult) -> (preserved: [String], staged: [String]) {
        switch result {
        case let .committed(_, preserved):
            return (preserved.map { [$0.relativePath] } ?? [], [])
        case let .conflict(_, preserved, staged, _):
            return (preserved.map { [$0.relativePath] } ?? [], staged.map { [$0.relativePath] } ?? [])
        case let .stopped(_, preserved, staged):
            return (preserved.map { [$0.relativePath] } ?? [], staged.map { [$0.relativePath] } ?? [])
        default:
            return ([], [])
        }
    }

    private func advance(
        manifest: inout InstallManifest,
        plan: DeploymentPlan,
        logical: LogicalRoot,
        relative: String,
        digest: String,
        owners: [String],
        source: String
    ) async throws {
        let (generation, generations) = ownerGenerations(plan: plan, owners: owners)
        let revision = revisionId(plan: plan, owners: owners)
        let previous = manifest.entries.first { $0.logicalRoot == logical.rawValue && $0.relativePath == relative }
        let record = InstallRecord(
            logicalRoot: logical.rawValue,
            relativePath: relative,
            revisionId: revision,
            contentDigest: digest,
            generation: generation,
            ownerIds: owners.sorted(),
            ownerGenerations: generations,
            managementState: "bound",
            discoveryState: "expectedVisible",
            discoverySource: source,
            runtimeState: "notVerified",
            unboundOwnerIds: previous?.unboundOwnerIds ?? []
        )
        upsert(&manifest, record)
        try await store.writeManifest(manifest)
    }

    private func openAnchor(_ root: LogicalRoot, context: DeploymentContext) throws -> AnchoredRoot? {
        let url = context.layout.anchorDirectory(for: root)
        try RealAgentGuard.check(url)
        var info = stat()
        let rc = url.withUnsafeFileSystemRepresentation { pointer -> Int32 in
            guard let pointer else { return -1 }
            return Darwin.lstat(pointer, &info)
        }
        if rc != 0 {
            if errno != ENOENT {
                throw DeploymentPathError.io("lstat anchor: \(String(cString: strerror(errno)))")
            }
            if context.forceDisableAutomaticReplace {
                return nil
            }
            try ensureDirectory(url)
        } else if posixKind(info.st_mode) == "symlink" {
            throw DeploymentPathError.symlinkRoot(root.rawValue)
        } else if posixKind(info.st_mode) != "directory" {
            throw DeploymentPathError.io("anchor is not a directory")
        }
        return try AnchoredRoot.open(url: url, forceDisableAutomaticReplace: context.forceDisableAutomaticReplace)
    }

    private func ensureDirectory(_ url: URL) throws {
        try RealAgentGuard.check(url)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            if !isDirectory.boolValue {
                throw DeploymentPathError.io("anchor path exists and is not a directory")
            }
            let info = try lstatStamp(url)
            if posixKind(info.st_mode) == "symlink" {
                throw DeploymentPathError.symlinkRoot(url.lastPathComponent)
            }
            return
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    }

    private func payloadDigestMismatch(_ operation: PlanOperation, payloads: [FixturePayload], layout: DiscoveryLayout) -> String? {
        guard let payload = payloads.first(where: { $0.operationId == operation.id.raw }) else {
            switch operation.kind {
            case .known(.removeManagedTarget), .known(.restoreBaseline), .known(.removeSkillSymlink), .known(.removeAntigravityManifestEntry):
                return nil
            default:
                return "payload missing for \(operation.id.raw)"
            }
        }
        for key in payload.files.keys where unsafeRelative(key) {
            return "payload path \(key) escapes the root"
        }
        guard case let .known(kind) = operation.kind else { return "unknown operation" }
        guard let output = operation.outputDigest?.raw else {
            return "output digest is required"
        }
        switch kind {
        case .upsertManagedFile:
            guard let bytes = singleFile(payload) else { return "file payload missing" }
            if ContentDigest.bytes(bytes) != output { return "file payload digest does not match outputDigest" }
        case .replaceManagedDirectory:
            if ContentDigest.tree(payload.files) != output { return "directory payload digest does not match outputDigest" }
        case .upsertCodexPresetKeys:
            guard let input = payload.presetInput, let label = payload.presetLabel else { return "preset payload missing" }
            if ContentDigest.preset(input: input, label: label) != output { return "preset payload digest does not match outputDigest" }
        case .createSkillSymlink:
            guard case let .known(root) = operation.logicalPath.root else { return "unknown link root" }
            let package = SkillPaths.packageDirectory(layout: layout, userScope: root == .claudeUserSkillLink, slug: operation.logicalPath.relativePath)
            let target = SkillPaths.relativeLink(fromDirectory: layout.anchorDirectory(for: root), to: package)
            if ContentDigest.text(target) != output { return "symlink target digest does not match outputDigest" }
        case .addAntigravityManifestEntry:
            let slug = payload.manifestSlug ?? operation.logicalPath.relativePath
            let package = SkillPaths.packageDirectory(layout: layout, userScope: true, slug: slug)
            if ContentDigest.text(package.path) != output { return "manifest entry digest does not match outputDigest" }
        default:
            break
        }
        return nil
    }

    private func forbidden(_ operation: PlanOperation, payloads: [FixturePayload]) -> String? {
        let relative = operation.logicalPath.relativePath
        let base = URL(fileURLWithPath: relative).lastPathComponent
        let names = (payloads.first { $0.operationId == operation.id.raw }?.files.keys.map { URL(fileURLWithPath: $0).lastPathComponent } ?? []) + [base]
        if CompilerGate.isCommandRoot(operation.logicalPath.root), names.contains("SKILL.md") {
            return "Command does not generate SKILL.md. No file was written."
        }
        let banned = ["AGENTS.md", "AGENTS.override.md", "CLAUDE.md", "CLAUDE.local.md", "GEMINI.md"]
        if CompilerGate.isRuleRoot(operation.logicalPath.root), let hit = names.first(where: { banned.contains($0) }) {
            return "Rule does not generate \(hit). Not writing AGENTS.md, CLAUDE.md, or GEMINI.md."
        }
        return nil
    }

    private func singleFile(_ payload: FixturePayload?) -> Data? {
        guard let files = payload?.files, files.count == 1 else { return nil }
        return files.values.first
    }

    private func identityMatches(_ expected: ExpectedExistingState, _ live: FileIdentity) -> Bool {
        guard let identity = expected.identity else { return false }
        guard let device = UInt64(identity.device.raw), let inode = UInt64(identity.inode.raw) else { return false }
        if device != live.device || inode != live.inode { return false }
        if let mode = expected.mode {
            let liveMode = String(format: "0%03o", live.mode & UInt32(0o777))
            if mode != liveMode { return false }
        }
        return true
    }

    private func manifestOwns(_ manifest: InstallManifest, logical: LogicalRoot, relative: String, owners: [String]) -> Bool {
        guard let record = manifest.entries.first(where: { $0.logicalRoot == logical.rawValue && $0.relativePath == relative }) else {
            return false
        }
        return Set(owners).isSubset(of: Set(record.ownerIds))
    }

    private func sharedRoot(_ root: LogicalRoot) -> Bool {
        switch root {
        case .agentsProjectSkills, .agentsUserSkills, .claudeProjectSkillLink, .claudeUserSkillLink, .antigravityUserSkillsManifest:
            return true
        default:
            return false
        }
    }

    private func sharedSource(_ root: LogicalRoot) -> String {
        sharedRoot(root) ? "shared-directory" : root.rawValue
    }

    private func packageStillPresent(_ logical: LogicalRoot, relative: String, layout: DiscoveryLayout) -> Bool {
        let root: LogicalRoot = logical == .agentsUserSkills || logical == .claudeUserSkillLink ? .agentsUserSkills : .agentsProjectSkills
        let url = layout.anchorDirectory(for: root).appendingPathComponent(relative)
        var info = stat()
        return Darwin.lstat(url.path, &info) == 0
    }

    private func newBaseline(
        logical: LogicalRoot,
        relative: String,
        present: Bool,
        filePresent: Bool,
        owners: [String],
        digest: String,
        now: Date
    ) -> OwnershipBaseline {
        OwnershipBaseline(
            baselineId: UUID().uuidString,
            logicalRoot: logical.rawValue,
            relativePath: relative,
            originallyPresent: present,
            fileOriginallyPresent: filePresent,
            ownerIds: owners,
            digest: digest,
            createdAt: iso(now)
        )
    }

    private func pendingUpdate(
        attempt: String,
        logical: LogicalRoot,
        relative: String,
        digest: String,
        plan: DeploymentPlan,
        owners: [String],
        source: String
    ) -> PendingManifestUpdate {
        let (generation, generations) = ownerGenerations(plan: plan, owners: owners)
        return PendingManifestUpdate(
            fileBackendAttemptId: attempt,
            logicalRoot: logical.rawValue,
            relativePath: relative,
            revisionId: revisionId(plan: plan, owners: owners),
            contentDigest: digest,
            generation: generation,
            ownerIds: owners.sorted(),
            ownerGenerations: generations,
            managementState: "bound",
            discoveryState: "expectedVisible",
            discoverySource: source,
            runtimeState: "notVerified",
            unboundOwnerIds: []
        )
    }

    private func record(from pending: PendingManifestUpdate) -> InstallRecord {
        InstallRecord(
            logicalRoot: pending.logicalRoot,
            relativePath: pending.relativePath,
            revisionId: pending.revisionId,
            contentDigest: pending.contentDigest,
            generation: pending.generation,
            ownerIds: pending.ownerIds,
            ownerGenerations: pending.ownerGenerations,
            managementState: pending.managementState,
            discoveryState: pending.discoveryState,
            discoverySource: pending.discoverySource,
            runtimeState: pending.runtimeState,
            unboundOwnerIds: pending.unboundOwnerIds
        )
    }

    private func ownerGenerations(plan: DeploymentPlan, owners: [String]) -> (String, [String: String]) {
        var map: [String: String] = [:]
        for member in plan.ownerSet where owners.contains(member.ownerId.raw) {
            map[member.ownerId.raw] = member.generation.raw
        }
        let generation = map.values.sorted().last ?? plan.localMappingGeneration.raw
        return (generation, map)
    }

    private func revisionId(plan: DeploymentPlan, owners: [String]) -> String {
        for member in plan.ownerSet where owners.contains(member.ownerId.raw) {
            return member.resolvedRevisionId.raw
        }
        return plan.ownerSet[0].resolvedRevisionId.raw
    }

    private func upsert(_ manifest: inout InstallManifest, _ record: InstallRecord) {
        if let index = manifest.entries.firstIndex(where: { $0.logicalRoot == record.logicalRoot && $0.relativePath == record.relativePath }) {
            manifest.entries[index] = record
        } else {
            manifest.entries.append(record)
        }
    }

    private func removeRecord(_ manifest: inout InstallManifest, logical: LogicalRoot, relative: String) {
        manifest.entries.removeAll { $0.logicalRoot == logical.rawValue && $0.relativePath == relative }
    }

    private func duplicateEntries(_ manifest: InstallManifest) -> Bool {
        var seen = Set<String>()
        for entry in manifest.entries {
            if !seen.insert(entry.logicalRoot + "\n" + entry.relativePath).inserted {
                return true
            }
        }
        return false
    }

    private func mapBackend(_ error: FileBackendError) -> Step {
        switch error.code {
        case .automaticReplaceDisabled:
            return step(stop: true, code: "disabled", message: "automatic replace is disabled; FileManager overwrite was not used")
        case .externalWriteConflict:
            return step(stop: true, conflict: true, code: error.code.rawValue, message: error.message)
        case .rootIdentityChanged:
            return step(stop: true, code: error.code.rawValue, message: error.message)
        case .alreadyExists:
            return step(stop: true, conflict: true, code: "EXTERNAL_WRITE_CONFLICT", message: "exclusive create found an existing file and did not overwrite it")
        case .recoveryRequired:
            return step(stop: true, recovery: true, code: "RECOVERY_REQUIRED", message: error.message)
        default:
            return step(stop: true, code: error.code.rawValue, message: error.message)
        }
    }

    private func pathOutcome(_ error: DeploymentPathError) -> DeploymentOutcome {
        switch error {
        case .refusingRealHome:
            return outcome(status: "refused", code: "PRECONDITION_FAILED", message: "refusing to scan or write the real home directory")
        case let .refusingRealAgentDirectory(path):
            return outcome(status: "refused", code: "PRECONDITION_FAILED", message: "refusing real agent directory \(path)")
        case let .symlinkRoot(name):
            return outcome(status: "refused", code: "ROOT_IDENTITY_CHANGED", message: "root \(name) is a symlink; no file was written through it")
        case let .io(message):
            return outcome(status: "refused", code: "IO", message: message)
        }
    }

    private func step(
        stop: Bool = false,
        interrupted: Bool = false,
        conflict: Bool = false,
        recovery: Bool = false,
        code: String? = nil,
        message: String,
        files: [String] = [],
        owners: [String] = [],
        management: String? = nil,
        discovery: String? = nil,
        source: String? = nil,
        runtime: String? = nil,
        preserved: [String] = [],
        staged: [String] = []
    ) -> Step {
        Step(
            stop: stop,
            interrupted: interrupted,
            conflict: conflict,
            recovery: recovery,
            code: code,
            message: message,
            filesWritten: files,
            ownerIdsAdvanced: owners,
            managementState: management,
            discoveryState: discovery,
            discoverySource: source,
            runtimeState: runtime,
            preservedRelativePaths: preserved,
            stagedRelativePaths: staged
        )
    }

    private func outcome(
        status: String,
        code: String?,
        message: String,
        filesWritten: [String] = [],
        ownerIdsAdvanced: [String] = [],
        managementState: String? = nil,
        discoveryState: String? = nil,
        discoverySource: String? = nil,
        runtimeState: String? = nil,
        preserved: [String] = [],
        staged: [String] = []
    ) -> DeploymentOutcome {
        DeploymentOutcome(
            status: status,
            code: code,
            message: message,
            filesWritten: filesWritten,
            ownerIdsAdvanced: ownerIdsAdvanced,
            managementState: managementState,
            discoveryState: discoveryState,
            discoverySource: discoverySource,
            runtimeState: runtimeState,
            profileDeployable: false,
            preservedRelativePaths: preserved,
            stagedRelativePaths: staged
        )
    }

    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private func pathLabel(_ root: LogicalRoot, _ relative: String) -> String {
        root.rawValue + "/" + relative
    }
}
