import { sql } from 'drizzle-orm';
import type { ExternalReference } from '@agent-hub/dto';
import {
  boolean,
  check,
  index,
  integer,
  jsonb,
  pgTable,
  text,
  timestamp,
  uniqueIndex,
  uuid,
  type AnyPgColumn,
} from 'drizzle-orm/pg-core';

const timestamptz = (name: string) => timestamp(name, { withTimezone: true, mode: 'date' });

export const users = pgTable(
  'users',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    displayName: text('display_name').notNull(),
    passwordHash: text('password_hash').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
    updatedAt: timestamptz('updated_at').notNull().defaultNow(),
  },
  (table) => [uniqueIndex('users_display_name_uidx').on(table.displayName)],
);

export const oidcIdentities = pgTable(
  'oidc_identities',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    issuer: text('issuer').notNull(),
    subject: text('subject').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('oidc_identities_issuer_subject_uidx').on(table.issuer, table.subject),
    uniqueIndex('oidc_identities_user_issuer_uidx').on(table.userId, table.issuer),
  ],
);

export const oidcTransactions = pgTable(
  'oidc_transactions',
  {
    stateHash: text('state_hash').primaryKey(),
    nonce: text('nonce').notNull(),
    verifier: text('verifier').notNull(),
    expiresAt: timestamptz('expires_at').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [check('oidc_transactions_state_hash_check', sql`${table.stateHash} ~ '^[0-9a-f]{64}$'`)],
);

export const oidcHandoffs = pgTable(
  'oidc_handoffs',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    codeHash: text('code_hash').notNull(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    expiresAt: timestamptz('expires_at').notNull(),
    usedAt: timestamptz('used_at'),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('oidc_handoffs_code_hash_uidx').on(table.codeHash),
    check('oidc_handoffs_code_hash_check', sql`${table.codeHash} ~ '^[0-9a-f]{64}$'`),
  ],
);

export const sessions = pgTable(
  'sessions',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    tokenHash: text('token_hash').notNull(),
    expiresAt: timestamptz('expires_at').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('sessions_token_hash_uidx').on(table.tokenHash),
    index('sessions_user_idx').on(table.userId),
    check('sessions_token_hash_check', sql`${table.tokenHash} ~ '^[0-9a-f]{64}$'`),
  ],
);

export const devices = pgTable(
  'devices',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    name: text('name').notNull(),
    credentialId: uuid('credential_id'),
    lastSeenAt: timestamptz('last_seen_at'),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [index('devices_user_idx').on(table.userId)],
);

export const accessTokens = pgTable(
  'access_tokens',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    deviceId: uuid('device_id').references(() => devices.id, { onDelete: 'set null' }),
    label: text('label').notNull(),
    tokenHash: text('token_hash').notNull(),
    preview: text('preview').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
    revokedAt: timestamptz('revoked_at'),
  },
  (table) => [
    uniqueIndex('access_tokens_token_hash_uidx').on(table.tokenHash),
    index('access_tokens_user_idx').on(table.userId),
    check('access_tokens_token_hash_check', sql`${table.tokenHash} ~ '^[0-9a-f]{64}$'`),
    check('access_tokens_preview_check', sql`char_length(${table.preview}) >= 4`),
  ],
);

export const assets = pgTable(
  'assets',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    kind: text('kind').notNull(),
    storageMode: text('storage_mode').notNull().default('hosted'),
    externalReference: jsonb('external_reference').$type<ExternalReference>(),
    slug: text('slug').notNull(),
    title: text('title').notNull(),
    description: text('description'),
    tags: text('tags')
      .array()
      .notNull()
      .default(sql`ARRAY[]::text[]`),
    favorite: boolean('favorite').notNull().default(false),
    headRevisionId: uuid('head_revision_id'),
    sourceName: text('source_name'),
    sourceExternalId: text('source_external_id'),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
    updatedAt: timestamptz('updated_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('assets_user_slug_uidx').on(table.userId, table.slug),
    index('assets_user_updated_idx').on(table.userId, table.updatedAt),
    index('assets_user_storage_mode_idx').on(table.userId, table.storageMode),
    check('assets_storage_mode_check', sql`${table.storageMode} in ('hosted', 'externalReference')`),
    check('assets_external_reference_consistency_check', sql`(
      (${table.storageMode} = 'hosted' AND ${table.externalReference} IS NULL)
      OR (${table.storageMode} = 'externalReference' AND ${table.externalReference} IS NOT NULL
        AND ${table.kind} = 'skill' AND ${table.headRevisionId} IS NULL)
    )`),
    check('assets_kind_check', sql`${table.kind} in ('command', 'skill', 'prompt', 'rule')`),
  ],
);

export const revisions = pgTable(
  'revisions',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    assetId: uuid('asset_id')
      .notNull()
      .references(() => assets.id, { onDelete: 'cascade' }),
    kind: text('kind').notNull(),
    baseRevisionId: uuid('base_revision_id'),
    contentDigest: text('content_digest').notNull(),
    sourceObjectKey: text('source_object_key'),
    manifest: jsonb('manifest')
      .notNull()
      .default(sql`'[]'::jsonb`),
    content: jsonb('content').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [
    index('revisions_asset_created_idx').on(table.assetId, table.createdAt),
    index('revisions_user_idx').on(table.userId),
    uniqueIndex('revisions_source_object_key_uidx')
      .on(table.sourceObjectKey)
      .where(sql`${table.sourceObjectKey} is not null`),
    check('revisions_kind_check', sql`${table.kind} in ('command', 'skill', 'prompt', 'rule')`),
    check('revisions_digest_check', sql`${table.contentDigest} ~ '^[0-9a-f]{64}$'`),
  ],
);

export const jobs = pgTable(
  'jobs',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    type: text('type').notNull(),
    status: text('status').notNull().default('pending'),
    payload: jsonb('payload').notNull(),
    attempts: integer('attempts').notNull().default(0),
    runAt: timestamptz('run_at').notNull().defaultNow(),
    leaseId: uuid('lease_id'),
    lastError: text('last_error'),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
    updatedAt: timestamptz('updated_at').notNull().defaultNow(),
  },
  (table) => [
    index('jobs_status_run_at_idx').on(table.status, table.runAt),
    index('jobs_user_idx').on(table.userId),
    check(
      'jobs_type_check',
      sql`${table.type} in ('verify_upload', 'compile_artifact', 'reconcile_bindings', 'cleanup_objects')`,
    ),
    check('jobs_status_check', sql`${table.status} in ('pending', 'running', 'succeeded', 'failed')`),
  ],
);

export const uploadSessions = pgTable(
  'upload_sessions',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    assetId: uuid('asset_id')
      .notNull()
      .references(() => assets.id, { onDelete: 'cascade' }),
    state: text('state').notNull(),
    baseRevisionId: uuid('base_revision_id'),
    contentDigest: text('content_digest').notNull(),
    byteLength: integer('byte_length').notNull(),
    fileCount: integer('file_count').notNull(),
    content: jsonb('content').notNull(),
    stagingKey: text('staging_key').notNull(),
    revisionId: uuid('revision_id'),
    jobId: uuid('job_id').references(() => jobs.id, { onDelete: 'set null' }),
    publishedKey: text('published_key'),
    expiresAt: timestamptz('expires_at').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
    updatedAt: timestamptz('updated_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('upload_sessions_staging_key_uidx').on(table.stagingKey),
    uniqueIndex('upload_sessions_revision_uidx').on(table.revisionId).where(sql`${table.revisionId} is not null`),
    uniqueIndex('upload_sessions_job_uidx').on(table.jobId).where(sql`${table.jobId} is not null`),
    index('upload_sessions_user_idx').on(table.userId),
    check(
      'upload_sessions_state_check',
      sql`${table.state} in ('open', 'validating', 'published', 'failed', 'expired')`,
    ),
    check('upload_sessions_digest_check', sql`${table.contentDigest} ~ '^[0-9a-f]{64}$'`),
    check('upload_sessions_byte_length_check', sql`${table.byteLength} > 0 and ${table.byteLength} <= 33554432`),
    check('upload_sessions_file_count_check', sql`${table.fileCount} > 0 and ${table.fileCount} <= 200`),
    check('upload_sessions_staging_key_check', sql`${table.stagingKey} like 'staging/%/%/source.bundle'`),
  ],
);

export const idempotencyKeys = pgTable(
  'idempotency_keys',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    operation: text('operation').notNull(),
    idempotencyKey: text('idempotency_key').notNull(),
    requestHash: text('request_hash').notNull(),
    response: jsonb('response').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('idempotency_keys_user_op_key_uidx').on(table.userId, table.operation, table.idempotencyKey),
    check('idempotency_keys_request_hash_check', sql`${table.requestHash} ~ '^[0-9a-f]{64}$'`),
  ],
);

function decimalCheck(column: AnyPgColumn, name: string) {
  return check(name, sql`${column} ~ '^(0|[1-9][0-9]*)$'`);
}

export const projects = pgTable(
  'projects',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    name: text('name').notNull(),
    repositoryHint: text('repository_hint'),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
    updatedAt: timestamptz('updated_at').notNull().defaultNow(),
  },
  (table) => [index('projects_user_idx').on(table.userId), check('projects_name_check', sql`char_length(${table.name}) > 0`)],
);

export const deviceProjects = pgTable(
  'device_projects',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    deviceId: uuid('device_id')
      .notNull()
      .references(() => devices.id, { onDelete: 'cascade' }),
    projectId: uuid('project_id')
      .notNull()
      .references(() => projects.id, { onDelete: 'cascade' }),
    localInstanceId: uuid('local_instance_id').notNull(),
    generation: text('generation').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
    updatedAt: timestamptz('updated_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('device_projects_device_instance_uidx').on(table.deviceId, table.localInstanceId),
    index('device_projects_user_idx').on(table.userId),
    decimalCheck(table.generation, 'device_projects_generation_check'),
  ],
);

export const bindings = pgTable(
  'bindings',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    assetId: uuid('asset_id')
      .notNull()
      .references(() => assets.id, { onDelete: 'cascade' }),
    scope: text('scope').notNull(),
    projectId: uuid('project_id').references(() => projects.id, { onDelete: 'cascade' }),
    targets: jsonb('targets').notNull(),
    revisionSelector: jsonb('revision_selector').notNull(),
    enabled: boolean('enabled').notNull(),
    generation: text('generation').notNull(),
    requiredSemantics: jsonb('required_semantics'),
    resolvedRevisionId: uuid('resolved_revision_id').references(() => revisions.id, { onDelete: 'set null' }),
    tombstonedAt: timestamptz('tombstoned_at'),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
    updatedAt: timestamptz('updated_at').notNull().defaultNow(),
  },
  (table) => [
    index('bindings_user_asset_idx').on(table.userId, table.assetId),
    decimalCheck(table.generation, 'bindings_generation_check'),
    check('bindings_scope_check', sql`${table.scope} in ('user', 'project')`),
    check(
      'bindings_scope_project_check',
      sql`(${table.scope} = 'project' and ${table.projectId} is not null) or (${table.scope} = 'user' and ${table.projectId} is null)`,
    ),
  ],
);

export const deviceSubscriptions = pgTable(
  'device_subscriptions',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    deviceId: uuid('device_id')
      .notNull()
      .references(() => devices.id, { onDelete: 'cascade' }),
    bindingId: uuid('binding_id')
      .notNull()
      .references(() => bindings.id, { onDelete: 'cascade' }),
    localInstanceIds: uuid('local_instance_ids').array().notNull(),
    enabled: boolean('enabled').notNull(),
    generation: text('generation').notNull(),
    tombstonedAt: timestamptz('tombstoned_at'),
    updatedAt: timestamptz('updated_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('device_subscriptions_device_binding_uidx').on(table.deviceId, table.bindingId),
    index('device_subscriptions_user_idx').on(table.userId),
    decimalCheck(table.generation, 'device_subscriptions_generation_check'),
    check('device_subscriptions_tombstone_check', sql`${table.tombstonedAt} is null or ${table.enabled} = false`),
  ],
);

export const agentProfiles = pgTable(
  'agent_profiles',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    deviceId: uuid('device_id')
      .notNull()
      .references(() => devices.id, { onDelete: 'cascade' }),
    product: text('product').notNull(),
    surface: text('surface').notNull(),
    version: text('version').notNull(),
    adapterVersion: text('adapter_version').notNull(),
    generation: text('generation').notNull(),
    support: text('support').notNull(),
    evidence: jsonb('evidence').notNull(),
    runtimeVerified: boolean('runtime_verified').notNull(),
    capabilitiesDigest: text('capabilities_digest'),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
    updatedAt: timestamptz('updated_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('agent_profiles_device_product_surface_uidx').on(table.deviceId, table.product, table.surface),
    decimalCheck(table.generation, 'agent_profiles_generation_check'),
    check(
      'agent_profiles_product_check',
      sql`${table.product} in ('claude', 'grok', 'codex', 'antigravity', 'cursor', 'opencode', 'gemini_cli', 'github_copilot', 'openclaw', 'trae', 'cline', 'kimi', 'pi', 'qoder', 'trae_cn', 'zcode', 'hermes', 'workbuddy', 'deepseek_harness', 'catpaw')`,
    ),
    check('agent_profiles_support_check', sql`${table.support} in ('native', 'native_limited', 'unsupported', 'unknown')`),
    check(
      'agent_profiles_capabilities_digest_check',
      sql`${table.capabilitiesDigest} is null or ${table.capabilitiesDigest} ~ '^[0-9a-f]{64}$'`,
    ),
    check(
      'agent_profiles_surface_check',
      sql`strpos(${table.surface}, '/') <> 1 and strpos(${table.surface}, chr(92)) = 0 and position('..' in ${table.surface}) = 0`,
    ),
  ],
);

export const artifacts = pgTable(
  'artifacts',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    revisionId: uuid('revision_id')
      .notNull()
      .references(() => revisions.id, { onDelete: 'cascade' }),
    adapterVersion: text('adapter_version').notNull(),
    profileKey: text('profile_key').notNull(),
    digest: text('digest').notNull(),
    objectKey: text('object_key').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [
    index('artifacts_revision_idx').on(table.revisionId),
    uniqueIndex('artifacts_object_key_uidx').on(table.objectKey),
    check('artifacts_digest_check', sql`${table.digest} ~ '^[0-9a-f]{64}$'`),
    check(
      'artifacts_object_key_check',
      sql`${table.objectKey} like 'accounts/%' and position('..' in ${table.objectKey}) = 0`,
    ),
  ],
);

export const deploymentPlans = pgTable(
  'deployment_plans',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    deviceId: uuid('device_id')
      .notNull()
      .references(() => devices.id, { onDelete: 'cascade' }),
    localInstanceId: uuid('local_instance_id').notNull(),
    planDigest: text('plan_digest').notNull(),
    expiresAt: timestamptz('expires_at').notNull(),
    ownerSetDigest: text('owner_set_digest').notNull(),
    ownerSet: jsonb('owner_set').notNull(),
    targetGroupId: text('target_group_id').notNull(),
    logicalRoot: text('logical_root').notNull(),
    relativePath: text('relative_path').notNull(),
    localMappingGeneration: text('local_mapping_generation').notNull(),
    rootIdentityDigest: text('root_identity_digest').notNull(),
    generations: jsonb('generations').notNull(),
    capabilitySnapshotDigest: text('capability_snapshot_digest').notNull(),
    operations: jsonb('operations').notNull(),
    diagnostics: jsonb('diagnostics').notNull(),
    executionProfiles: jsonb('execution_profiles').notNull(),
    discoveredReaders: jsonb('discovered_readers').notNull(),
    outputDigest: text('output_digest'),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [
    index('deployment_plans_device_idx').on(table.deviceId, table.createdAt),
    check('deployment_plans_plan_digest_check', sql`${table.planDigest} ~ '^[0-9a-f]{64}$'`),
    check('deployment_plans_owner_set_digest_check', sql`${table.ownerSetDigest} ~ '^[0-9a-f]{64}$'`),
    check('deployment_plans_root_digest_check', sql`${table.rootIdentityDigest} ~ '^[0-9a-f]{64}$'`),
    check('deployment_plans_capability_digest_check', sql`${table.capabilitySnapshotDigest} ~ '^[0-9a-f]{64}$'`),
    check(
      'deployment_plans_output_digest_check',
      sql`${table.outputDigest} is null or ${table.outputDigest} ~ '^[0-9a-f]{64}$'`,
    ),
    decimalCheck(table.localMappingGeneration, 'deployment_plans_mapping_generation_check'),
    check(
      'deployment_plans_relative_path_check',
      sql`strpos(${table.relativePath}, '/') <> 1 and strpos(${table.relativePath}, chr(92)) = 0 and position('..' in ${table.relativePath}) = 0`,
    ),
  ],
);

export const deploymentAttempts = pgTable(
  'deployment_attempts',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    planId: uuid('plan_id')
      .notNull()
      .references(() => deploymentPlans.id, { onDelete: 'cascade' }),
    deviceId: uuid('device_id')
      .notNull()
      .references(() => devices.id, { onDelete: 'cascade' }),
    idempotencyKey: text('idempotency_key').notNull(),
    requestHash: text('request_hash').notNull(),
    acceptedGenerations: jsonb('accepted_generations').notNull(),
    startBefore: timestamptz('start_before').notNull(),
    phase: text('phase').notNull(),
    writingStarted: boolean('writing_started').notNull().default(false),
    response: jsonb('response').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('deployment_attempts_user_key_uidx').on(table.userId, table.idempotencyKey),
    index('deployment_attempts_plan_idx').on(table.planId),
    check('deployment_attempts_request_hash_check', sql`${table.requestHash} ~ '^[0-9a-f]{64}$'`),
  ],
);

export const deploymentReceipts = pgTable(
  'deployment_receipts',
  {
    id: uuid('id').primaryKey().defaultRandom(),
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    planId: uuid('plan_id')
      .notNull()
      .references(() => deploymentPlans.id, { onDelete: 'cascade' }),
    operationId: uuid('operation_id').notNull(),
    attemptId: uuid('attempt_id')
      .notNull()
      .references(() => deploymentAttempts.id, { onDelete: 'cascade' }),
    idempotencyKey: text('idempotency_key').notNull(),
    requestHash: text('request_hash').notNull(),
    phase: text('phase').notNull(),
    groupId: text('group_id').notNull(),
    ownerSetDigest: text('owner_set_digest').notNull(),
    outputDigest: text('output_digest'),
    body: jsonb('body').notNull(),
    appliedAt: timestamptz('applied_at').notNull(),
    createdAt: timestamptz('created_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('deployment_receipts_user_key_uidx').on(table.userId, table.idempotencyKey),
    check('deployment_receipts_request_hash_check', sql`${table.requestHash} ~ '^[0-9a-f]{64}$'`),
    check('deployment_receipts_owner_set_digest_check', sql`${table.ownerSetDigest} ~ '^[0-9a-f]{64}$'`),
  ],
);

export const ownerObservations = pgTable(
  'owner_observations',
  {
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    deviceId: uuid('device_id')
      .notNull()
      .references(() => devices.id, { onDelete: 'cascade' }),
    targetGroupId: text('target_group_id').notNull(),
    ownerId: uuid('owner_id').notNull(),
    observedRevisionId: uuid('observed_revision_id').notNull(),
    observedDigest: text('observed_digest').notNull(),
    observedGeneration: text('observed_generation').notNull(),
    planId: uuid('plan_id').notNull(),
    attemptId: uuid('attempt_id').notNull(),
    receiptId: uuid('receipt_id').notNull(),
    appliedAt: timestamptz('applied_at').notNull(),
    managementState: text('management_state').notNull(),
    discoveryState: text('discovery_state').notNull(),
    discoverySource: text('discovery_source'),
    runtimeState: text('runtime_state').notNull(),
  },
  (table) => [
    uniqueIndex('owner_observations_target_owner_uidx').on(table.deviceId, table.targetGroupId, table.ownerId),
    check('owner_observations_digest_check', sql`${table.observedDigest} ~ '^[0-9a-f]{64}$'`),
    decimalCheck(table.observedGeneration, 'owner_observations_generation_check'),
  ],
);

export const syncCounters = pgTable('sync_counters', {
  userId: uuid('user_id')
    .primaryKey()
    .references(() => users.id, { onDelete: 'cascade' }),
  cursor: text('cursor').notNull().default('0'),
});

export const syncChanges = pgTable(
  'sync_changes',
  {
    userId: uuid('user_id')
      .notNull()
      .references(() => users.id, { onDelete: 'cascade' }),
    sequence: text('sequence').notNull(),
    resource: text('resource').notNull(),
    resourceId: uuid('resource_id'),
    revisionId: uuid('revision_id'),
    op: text('op').notNull(),
    occurredAt: timestamptz('occurred_at').notNull().defaultNow(),
  },
  (table) => [
    uniqueIndex('sync_changes_user_sequence_uidx').on(table.userId, table.sequence),
    decimalCheck(table.sequence, 'sync_changes_sequence_check'),
    check('sync_changes_op_check', sql`${table.op} in ('upsert', 'delete')`),
  ],
);

export type UserRow = typeof users.$inferSelect;
export type DeviceRow = typeof devices.$inferSelect;
export type AccessTokenRow = typeof accessTokens.$inferSelect;
export type AssetRow = typeof assets.$inferSelect;
export type RevisionRow = typeof revisions.$inferSelect;
export type JobRow = typeof jobs.$inferSelect;
export type UploadSessionRow = typeof uploadSessions.$inferSelect;
export type DeviceProjectRow = typeof deviceProjects.$inferSelect;
export type BindingRow = typeof bindings.$inferSelect;
export type DeviceSubscriptionRow = typeof deviceSubscriptions.$inferSelect;
export type AgentProfileRow = typeof agentProfiles.$inferSelect;
export type ArtifactRow = typeof artifacts.$inferSelect;
export type DeploymentPlanRow = typeof deploymentPlans.$inferSelect;
