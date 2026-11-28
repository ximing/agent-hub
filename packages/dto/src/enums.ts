import { z } from 'zod';

export const ASSET_KINDS = ['command', 'skill', 'prompt', 'rule'] as const;
export const ASSET_STORAGE_MODES = ['hosted', 'externalReference'] as const;
export type AssetStorageMode = (typeof ASSET_STORAGE_MODES)[number];
export const assetStorageModeSchema = requestEnum(ASSET_STORAGE_MODES);
export const assetStorageModeResponseSchema = preservedEnum(ASSET_STORAGE_MODES);
export const SUPPORT_STATUSES = ['native', 'native_limited', 'unsupported', 'unknown'] as const;
export const EVIDENCE_KINDS = ['docs', 'source', 'runtime'] as const;
export const DEPLOYMENT_PHASES = [
  'planned',
  'queued',
  'downloading',
  'staged',
  'applying',
  'filesApplied',
  'pendingReload',
  'verified',
  'conflict',
  'failed',
  'canceled',
  'partiallyApplied',
  'recoveryRequired',
] as const;
export const MANAGEMENT_STATES = ['bound', 'unbound', 'conflict'] as const;
export const DISCOVERY_STATES = ['expectedVisible', 'expectedNotVisible', 'unknown'] as const;
export const RUNTIME_STATES = ['notVerified', 'pendingReload', 'verified'] as const;
export const ERROR_CODES = [
  'UNAUTHENTICATED',
  'FORBIDDEN',
  'NOT_FOUND',
  'VALIDATION',
  'CONFLICT',
  'IDEMPOTENCY_REPLAY',
  'STALE_PLAN',
  'TARGET_PATH_CONFLICT',
  'CROSS_READER_SEMANTIC_GAP',
  'TARGET_ISOLATION_UNSUPPORTED',
  'EXTERNAL_WRITE_CONFLICT',
  'ROOT_IDENTITY_CHANGED',
  'RECOVERY_REQUIRED',
  'PENDING_COMPILATION',
  'UNSUPPORTED',
  'PRECONDITION_FAILED',
  'UNSUPPORTED_RULE_TRIGGER',
] as const;
export const REVISION_SELECTOR_KINDS = ['pinned', 'followLatest'] as const;
export const LOGICAL_ROOTS = [
  'claudeProjectCommands',
  'claudeUserCommands',
  'grokProjectCommands',
  'grokUserCommands',
  'claudeProjectRules',
  'claudeUserRules',
  'antigravityProjectRules',
  'antigravityUserRules',
  'agentsProjectSkills',
  'agentsUserSkills',
  'claudeProjectSkills',
  'claudeUserSkills',
  'antigravityUserSkills',
  'claudeProjectSkillLink',
  'claudeUserSkillLink',
  'antigravityUserSkillsManifest',
  'codexUserPresetSlot',
  'codexProjectPresetSlot',
  'cursorUserSkills',
  'cursorProjectSkills',
  'opencodeUserSkills',
  'opencodeProjectSkills',
  'geminiCliUserSkills',
  'geminiCliProjectSkills',
  'githubCopilotUserSkills',
  'githubCopilotProjectSkills',
  'openclawUserSkills',
  'openclawProjectSkills',
  'traeUserSkills',
  'traeProjectSkills',
  'kimiUserSkills',
  'kimiProjectSkills',
  'piUserSkills',
  'piProjectSkills',
  'qoderUserSkills',
  'qoderProjectSkills',
  'traeCnUserSkills',
  'traeCnProjectSkills',
  'zcodeUserSkills',
  'zcodeProjectSkills',
  'hermesUserSkills',
  'hermesProjectSkills',
  'workbuddyUserSkills',
  'workbuddyProjectSkills',
  'deepseekHarnessUserSkills',
  'deepseekHarnessProjectSkills',
  'catpawUserSkills',
  'catpawProjectSkills',
] as const;
export const LOCAL_OPERATION_KINDS = [
  'upsertManagedFile',
  'replaceManagedDirectory',
  'upsertCodexPresetKeys',
  'createSkillSymlink',
  'removeSkillSymlink',
  'addAntigravityManifestEntry',
  'removeAntigravityManifestEntry',
  'removeManagedTarget',
  'restoreBaseline',
] as const;
export const SEMANTIC_EXPRESSIONS = ['preserved', 'unsupported', 'unknown', 'nativeDefault'] as const;
/** `modelSelectable` is the v0 token for the protocol's "允许模型选择". */
export const INVOCATION_MODES = ['userOnly', 'modelSelectable'] as const;
export const EXISTING_NODE_KINDS = ['absent', 'file', 'directory', 'symlink'] as const;
export const BINDING_SCOPES = ['user', 'project'] as const;
export const AGENT_PRODUCTS = [
  'claude',
  'grok',
  'codex',
  'antigravity',
  'cursor',
  'opencode',
  'gemini_cli',
  'github_copilot',
  'openclaw',
  'trae',
  'cline',
  'kimi',
  'pi',
  'qoder',
  'trae_cn',
  'zcode',
  'hermes',
  'workbuddy',
  'deepseek_harness',
  'catpaw',
] as const;
export const MATCH_BASES = ['project', 'sessionPrimaryCwd'] as const;
export const RULE_TRIGGER_EVENTS = ['read', 'write', 'edit', 'singleFileBash'] as const;
export const UPLOAD_SESSION_STATES = ['open', 'validating', 'published', 'failed', 'expired'] as const;
export const JOB_TYPES = ['verify_upload', 'compile_artifact', 'reconcile_bindings', 'cleanup_objects'] as const;
export const JOB_STATUSES = ['pending', 'running', 'succeeded', 'failed'] as const;
export const SYNC_OPS = ['upsert', 'delete'] as const;
export const SYNC_RESOURCES = [
  'asset',
  'revision',
  'project',
  'device',
  'deviceProject',
  'binding',
  'deviceSubscription',
  'agentProfile',
  'artifact',
  'deploymentPlan',
  'deploymentReceipt',
  'job',
  'uploadSession',
  'accessToken',
] as const;

export type Preserved<T extends string> = { readonly known: T } | { readonly unknown: string };

export function isPreservedUnknown<T extends string>(
  value: Preserved<T>,
): value is { readonly unknown: string } {
  return 'unknown' in value;
}

export function preservedRaw<T extends string>(value: Preserved<T>): string {
  return isPreservedUnknown(value) ? value.unknown : value.known;
}

/** Membership is checked first, so a documented "unknown" stays `{known:"unknown"}`. */
export function classifyPreserved<const T extends readonly [string, ...string[]]>(
  raw: string,
  allowed: T,
): Preserved<T[number]> {
  for (const candidate of allowed) {
    if (candidate === raw) return { known: candidate };
  }
  return { unknown: raw };
}

type EnumValues<T extends readonly [string, ...string[]]> = T;

export function requestEnum<const T extends readonly [string, ...string[]]>(values: EnumValues<T>) {
  return z.enum(values);
}

/** Response enums stay strings so re-serialization does not wrap them. */
export function preservedEnum<const T extends readonly [string, ...string[]]>(_values: EnumValues<T>) {
  return z.string().min(1);
}

export const assetKindSchema = requestEnum(ASSET_KINDS);
export type AssetKind = z.infer<typeof assetKindSchema>;
export const assetKindResponseSchema = preservedEnum(ASSET_KINDS);

export const supportStatusSchema = requestEnum(SUPPORT_STATUSES);
export type SupportStatus = z.infer<typeof supportStatusSchema>;
export const supportStatusResponseSchema = preservedEnum(SUPPORT_STATUSES);

export const evidenceKindSchema = requestEnum(EVIDENCE_KINDS);
export type EvidenceKind = z.infer<typeof evidenceKindSchema>;
export const evidenceKindResponseSchema = preservedEnum(EVIDENCE_KINDS);

export const deploymentPhaseSchema = requestEnum(DEPLOYMENT_PHASES);
export type DeploymentPhase = z.infer<typeof deploymentPhaseSchema>;
export const deploymentPhaseResponseSchema = preservedEnum(DEPLOYMENT_PHASES);

export const managementStateSchema = requestEnum(MANAGEMENT_STATES);
export type ManagementState = z.infer<typeof managementStateSchema>;
export const managementStateResponseSchema = preservedEnum(MANAGEMENT_STATES);

export const discoveryStateSchema = requestEnum(DISCOVERY_STATES);
export type DiscoveryState = z.infer<typeof discoveryStateSchema>;
export const discoveryStateResponseSchema = preservedEnum(DISCOVERY_STATES);

export const runtimeStateSchema = requestEnum(RUNTIME_STATES);
export type RuntimeState = z.infer<typeof runtimeStateSchema>;
export const runtimeStateResponseSchema = preservedEnum(RUNTIME_STATES);

export const errorCodeSchema = requestEnum(ERROR_CODES);
export type ErrorCode = z.infer<typeof errorCodeSchema>;
export const errorCodeResponseSchema = preservedEnum(ERROR_CODES);

export const revisionSelectorKindSchema = requestEnum(REVISION_SELECTOR_KINDS);
export type RevisionSelectorKind = z.infer<typeof revisionSelectorKindSchema>;
export const revisionSelectorKindResponseSchema = preservedEnum(REVISION_SELECTOR_KINDS);

export const logicalRootSchema = requestEnum(LOGICAL_ROOTS);
export type LogicalRoot = z.infer<typeof logicalRootSchema>;
export const logicalRootResponseSchema = preservedEnum(LOGICAL_ROOTS);

export const localOperationKindSchema = requestEnum(LOCAL_OPERATION_KINDS);
export type LocalOperationKind = z.infer<typeof localOperationKindSchema>;
export const localOperationKindResponseSchema = preservedEnum(LOCAL_OPERATION_KINDS);

export const semanticExpressionSchema = requestEnum(SEMANTIC_EXPRESSIONS);
export type SemanticExpression = z.infer<typeof semanticExpressionSchema>;
export const semanticExpressionResponseSchema = preservedEnum(SEMANTIC_EXPRESSIONS);

export const invocationModeSchema = requestEnum(INVOCATION_MODES);
export type InvocationMode = z.infer<typeof invocationModeSchema>;
export const invocationModeResponseSchema = preservedEnum(INVOCATION_MODES);

export const existingNodeKindSchema = requestEnum(EXISTING_NODE_KINDS);
export type ExistingNodeKind = z.infer<typeof existingNodeKindSchema>;
export const existingNodeKindResponseSchema = preservedEnum(EXISTING_NODE_KINDS);

export const bindingScopeSchema = requestEnum(BINDING_SCOPES);
export type BindingScope = z.infer<typeof bindingScopeSchema>;
export const bindingScopeResponseSchema = preservedEnum(BINDING_SCOPES);

export const agentProductSchema = requestEnum(AGENT_PRODUCTS);
export type AgentProduct = z.infer<typeof agentProductSchema>;
export const agentProductResponseSchema = preservedEnum(AGENT_PRODUCTS);

export const matchBaseSchema = requestEnum(MATCH_BASES);
export type MatchBase = z.infer<typeof matchBaseSchema>;
export const matchBaseResponseSchema = preservedEnum(MATCH_BASES);

export const ruleTriggerEventSchema = requestEnum(RULE_TRIGGER_EVENTS);
export type RuleTriggerEvent = z.infer<typeof ruleTriggerEventSchema>;
export const ruleTriggerEventResponseSchema = preservedEnum(RULE_TRIGGER_EVENTS);

export const uploadSessionStateSchema = requestEnum(UPLOAD_SESSION_STATES);
export type UploadSessionState = z.infer<typeof uploadSessionStateSchema>;
export const uploadSessionStateResponseSchema = preservedEnum(UPLOAD_SESSION_STATES);

export const jobTypeSchema = requestEnum(JOB_TYPES);
export type JobType = z.infer<typeof jobTypeSchema>;
export const jobTypeResponseSchema = preservedEnum(JOB_TYPES);

export const jobStatusSchema = requestEnum(JOB_STATUSES);
export type JobStatus = z.infer<typeof jobStatusSchema>;
export const jobStatusResponseSchema = preservedEnum(JOB_STATUSES);

export const syncOpSchema = requestEnum(SYNC_OPS);
export type SyncOp = z.infer<typeof syncOpSchema>;
export const syncOpResponseSchema = preservedEnum(SYNC_OPS);

export const syncResourceSchema = requestEnum(SYNC_RESOURCES);
export type SyncResource = z.infer<typeof syncResourceSchema>;
export const syncResourceResponseSchema = preservedEnum(SYNC_RESOURCES);
