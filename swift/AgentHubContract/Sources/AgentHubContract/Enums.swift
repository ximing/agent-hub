public enum PreservedValue<Known: RawRepresentable & Equatable & Sendable>: Equatable, Sendable where Known.RawValue == String {
    case known(Known)
    case unknown(String)

    public var raw: String {
        switch self {
        case let .known(known):
            return known.rawValue
        case let .unknown(raw):
            return raw
        }
    }
}

public enum AssetKind: String, Equatable, Sendable, CaseIterable {
    case command, skill, prompt, rule
}

public enum AssetStorageMode: String, Codable, Equatable, Sendable {
    case hosted, externalReference
}

public enum SupportStatus: String, Equatable, Sendable, CaseIterable {
    case native
    case nativeLimited = "native_limited"
    case unsupported
    case unknown
}

public enum EvidenceKind: String, Equatable, Sendable, CaseIterable {
    case docs, source, runtime
}

public enum DeploymentPhase: String, Equatable, Sendable, CaseIterable {
    case planned, queued, downloading, staged, applying, filesApplied, pendingReload, verified, conflict, failed, canceled, partiallyApplied, recoveryRequired
}

public enum ManagementState: String, Equatable, Sendable, CaseIterable {
    case bound, unbound, conflict
}

public enum DiscoveryState: String, Equatable, Sendable, CaseIterable {
    case expectedVisible, expectedNotVisible, unknown
}

public enum RuntimeState: String, Equatable, Sendable, CaseIterable {
    case notVerified, pendingReload, verified
}

public enum ErrorCode: String, Equatable, Sendable, CaseIterable {
    case UNAUTHENTICATED
    case FORBIDDEN
    case NOT_FOUND
    case VALIDATION
    case CONFLICT
    case IDEMPOTENCY_REPLAY
    case STALE_PLAN
    case TARGET_PATH_CONFLICT
    case CROSS_READER_SEMANTIC_GAP
    case TARGET_ISOLATION_UNSUPPORTED
    case EXTERNAL_WRITE_CONFLICT
    case ROOT_IDENTITY_CHANGED
    case RECOVERY_REQUIRED
    case PENDING_COMPILATION
    case UNSUPPORTED
    case PRECONDITION_FAILED
    case UNSUPPORTED_RULE_TRIGGER
}

public enum RevisionSelectorKind: String, Equatable, Sendable, CaseIterable {
    case pinned, followLatest
}

public enum LogicalRoot: String, Equatable, Sendable, CaseIterable {
    case claudeProjectCommands
    case claudeUserCommands
    case grokProjectCommands
    case grokUserCommands
    case claudeProjectRules
    case claudeUserRules
    case antigravityProjectRules
    case antigravityUserRules
    case agentsProjectSkills
    case agentsUserSkills
    case claudeProjectSkills
    case claudeUserSkills
    case antigravityUserSkills
    case claudeProjectSkillLink
    case claudeUserSkillLink
    case antigravityUserSkillsManifest
    case codexUserPresetSlot
    case codexProjectPresetSlot
    case cursorUserSkills
    case cursorProjectSkills
    case opencodeUserSkills
    case opencodeProjectSkills
    case geminiCliUserSkills
    case geminiCliProjectSkills
    case githubCopilotUserSkills
    case githubCopilotProjectSkills
    case openclawUserSkills
    case openclawProjectSkills
    case traeUserSkills
    case traeProjectSkills
    case kimiUserSkills
    case kimiProjectSkills
    case piUserSkills
    case piProjectSkills
    case qoderUserSkills
    case qoderProjectSkills
    case traeCnUserSkills
    case traeCnProjectSkills
    case zcodeUserSkills
    case zcodeProjectSkills
    case hermesUserSkills
    case hermesProjectSkills
    case workbuddyUserSkills
    case workbuddyProjectSkills
    case deepseekHarnessUserSkills
    case deepseekHarnessProjectSkills
    case catpawUserSkills
    case catpawProjectSkills
}

public enum LocalOperationKind: String, Equatable, Sendable, CaseIterable {
    case upsertManagedFile
    case replaceManagedDirectory
    case upsertCodexPresetKeys
    case createSkillSymlink
    case removeSkillSymlink
    case addAntigravityManifestEntry
    case removeAntigravityManifestEntry
    case removeManagedTarget
    case restoreBaseline
}

public enum SemanticExpression: String, Equatable, Sendable, CaseIterable {
    case preserved, unsupported, unknown, nativeDefault
}

public enum InvocationMode: String, Equatable, Sendable, CaseIterable {
    case userOnly, modelSelectable
}

public enum ExistingNodeKind: String, Equatable, Sendable, CaseIterable {
    case absent, file, directory, symlink
}

public enum BindingScope: String, Equatable, Sendable, CaseIterable {
    case user, project
}

public enum AgentProduct: String, Equatable, Sendable, CaseIterable {
    case claude, grok, codex, antigravity
    case cursor, opencode
    case geminiCli = "gemini_cli"
    case githubCopilot = "github_copilot"
    case openclaw, trae, cline, kimi, pi, qoder
    case traeCn = "trae_cn"
    case zcode, hermes, workbuddy
    case deepseekHarness = "deepseek_harness"
    case catpaw
}

public enum MatchBase: String, Equatable, Sendable, CaseIterable {
    case project, sessionPrimaryCwd
}

public enum RuleTriggerEvent: String, Equatable, Sendable, CaseIterable {
    case read, write, edit, singleFileBash
}

public enum UploadSessionState: String, Equatable, Sendable, CaseIterable {
    case open, validating, published, failed, expired
}

public enum JobType: String, Equatable, Sendable, CaseIterable {
    case verify_upload, compile_artifact, reconcile_bindings, cleanup_objects
}

public enum JobStatus: String, Equatable, Sendable, CaseIterable {
    case pending, running, succeeded, failed
}

public enum SyncOp: String, Equatable, Sendable, CaseIterable {
    case upsert, delete
}

public enum SyncResource: String, Equatable, Sendable, CaseIterable {
    case asset, revision, project, device, deviceProject, binding, deviceSubscription, agentProfile, artifact, deploymentPlan, deploymentReceipt, job, uploadSession, accessToken
}
