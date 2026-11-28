import { NATIVE_SKILL_DIRECTORY_ENTRY, additionalSkillAgent } from '@agent-hub/dto';
import { assertServerInstallable } from '../assets/storage-mode-logic.js';
import { randomUUID } from 'node:crypto';
import {
  agentProfileSchema,
  artifactSchema,
  beginDeploymentResponseSchema,
  bindingSchema,
  commandContentSchema,
  type BindingRequest,
  deploymentPlanSchema,
  deploymentReceiptSchema,
  desiredStateSchema,
  deviceProjectSchema,
  deviceSubscriptionSchema,
  generationSnapshotSchema,
  ownerSetMemberSchema,
  projectSchema,
  requiredSemanticsSchema,
  revisionSelectorSchema,
  skillContentSchema,
  syncPageSchema,
  targetGroupIdIssue,
  type BeginDeploymentRequest,
  type BeginDeploymentResponse,
  type Binding,
  type DeploymentPlan,
  type DeploymentReceipt,
  type DesiredState,
  type DeviceProject,
  type DeviceSubscription,
  type ExpectedExistingState,
  type GenerationSnapshot,
  type JsonValue,
  type Project,
  type RequiredSemantics,
  type SyncPage,
} from '@agent-hub/dto';
import { and, desc, eq, inArray, sql } from 'drizzle-orm';
import { db, type Database, type DbTx } from '../db/index.js';
import {
  agentProfiles,
  artifacts,
  assets,
  bindings,
  deploymentAttempts,
  deploymentPlans,
  deploymentReceipts,
  deviceProjects,
  deviceSubscriptions,
  ownerObservations,
  idempotencyKeys,
  projects,
  revisions,
  syncChanges,
  syncCounters,
  type AgentProfileRow,
  type ArtifactRow,
  type AssetRow,
  type BindingRow,
  type DeploymentPlanRow,
  type DeviceProjectRow,
  type DeviceSubscriptionRow,
  type RevisionRow,
} from '../db/schema.js';
import { getOwnedDevice } from '../devices/device.service.js';
import { AppError, notFound } from '../errors.js';
import { isUniqueViolation } from '../db/pg-error.js';
import { toIso } from '../http/parse.js';
import { canonicalJson, sha256Hex } from '../revisions/canonical.js';
import { localDebugDeployment, readExecutionProfiles, type ExecutionProfile } from './gate.js';
import {
  assessBegin,
  automaticReaders,
  foldObserved,
  incrementDecimal,
  nativeEntryIssue,
  planPhysicalGroup,
  receiptAdvancesObserved,
  receiptMarksWritingStarted,
  semanticsText,
  syncSinceValid,
  type ObservedMark,
  type PlanFailure,
  type PlanGroupInput,
  type PlanOwnerInput,
} from './plan-logic.js';
import type {
  createDeploymentPlanRequestSchema,
  createProjectRequestSchema,
  patchBindingRequestSchema,
  putAgentProfileRequestSchema,
  putDeviceProjectRequestSchema,
  putSubscriptionRequestSchema,
} from './requests.js';
import { appendSync } from './sync-store.js';
import type { z } from 'zod';

const ADAPTER_VERSION = '2026-11-22';
const PLAN_TTL_MS = 15 * 60 * 1000;
const ATTEMPT_TTL_MS = 5 * 60 * 1000;
const PUBLISHED_SOURCE = /^accounts\/[0-9a-f-]{36}\/revisions\/[0-9a-f-]{36}\/source\.bundle$/;
const ADAPTER_DIGEST = sha256Hex(ADAPTER_VERSION);

type Query = Database | DbTx;
type PlanRequest = z.infer<typeof createDeploymentPlanRequestSchema>;
type ProjectRequest = z.infer<typeof createProjectRequestSchema>;
type DeviceProjectRequest = z.infer<typeof putDeviceProjectRequestSchema>;
type PatchBinding = z.infer<typeof patchBindingRequestSchema>;
type SubscriptionRequest = z.infer<typeof putSubscriptionRequestSchema>;
type ProfileRequest = z.infer<typeof putAgentProfileRequestSchema>;

interface Bundle {
  subscriptions: DeviceSubscriptionRow[];
  bindings: BindingRow[];
  assets: AssetRow[];
  revisions: RevisionRow[];
  artifacts: ArtifactRow[];
  deviceProjects: DeviceProjectRow[];
  profiles: AgentProfileRow[];
}

export async function createProject(userId: string, input: ProjectRequest): Promise<Project> {
  rejectNul(input.name, 'name');
  if (input.repositoryHint !== null) rejectNul(input.repositoryHint, 'repositoryHint');
  return db.transaction(async (tx) => {
    const [row] = await tx
      .insert(projects)
      .values({ userId, name: input.name, repositoryHint: input.repositoryHint })
      .returning();
    if (!row) throw new AppError(500, 'INTERNAL', 'Could not create project.', null);
    await appendSync(tx, userId, { resource: 'project', resourceId: row.id, revisionId: null, op: 'upsert' });
    return toProject(row);
  });
}

export async function listProjects(
  userId: string,
  window: { offset: number; limit: number },
): Promise<{ items: Project[]; nextCursor: string | null }> {
  const rows = await db
    .select()
    .from(projects)
    .where(eq(projects.userId, userId))
    .orderBy(desc(projects.updatedAt), desc(projects.id))
    .offset(window.offset)
    .limit(window.limit + 1);
  const page = rows.slice(0, window.limit).map((row) => toProject(row));
  const nextCursor = rows.length > window.limit ? String(window.offset + window.limit) : null;
  return { items: page, nextCursor };
}

export async function putDeviceProject(userId: string, id: string, input: DeviceProjectRequest): Promise<DeviceProject> {
  const device = await getOwnedDevice(userId, input.deviceId);
  if (!device) throw notFound('Device not found.');
  const project = await ownedProject(userId, input.projectId);
  if (!project) throw notFound('Project not found.');
  return db.transaction(async (tx) => {
    const [existing] = await tx
      .select()
      .from(deviceProjects)
      .where(and(eq(deviceProjects.id, id), eq(deviceProjects.userId, userId)))
      .for('update');
    if (!existing) {
      if (input.baseGeneration !== '0') throw generationConflict('0');
      const [row] = await tx
        .insert(deviceProjects)
        .values({
          id,
          userId,
          deviceId: input.deviceId,
          projectId: input.projectId,
          localInstanceId: input.localInstanceId,
          generation: '1',
        })
        .returning();
      if (!row) throw new AppError(500, 'INTERNAL', 'Could not map the project.', null);
      await appendSync(tx, userId, { resource: 'deviceProject', resourceId: row.id, revisionId: null, op: 'upsert' });
      return toDeviceProject(row);
    }
    if (existing.generation !== input.baseGeneration) throw generationConflict(existing.generation);
    const changed =
      existing.deviceId !== input.deviceId ||
      existing.projectId !== input.projectId ||
      existing.localInstanceId !== input.localInstanceId;
    if (!changed) return toDeviceProject(existing);
    const generation = incrementDecimal(existing.generation);
    const [row] = await tx
      .update(deviceProjects)
      .set({
        deviceId: input.deviceId,
        projectId: input.projectId,
        localInstanceId: input.localInstanceId,
        generation,
        updatedAt: new Date(),
      })
      .where(eq(deviceProjects.id, existing.id))
      .returning();
    if (!row) throw new AppError(500, 'INTERNAL', 'Could not map the project.', null);
    await appendSync(tx, userId, { resource: 'deviceProject', resourceId: row.id, revisionId: null, op: 'upsert' });
    return toDeviceProject(row);
  });
}

export async function createBinding(userId: string, input: BindingRequest, idempotencyKey: string | null = null): Promise<Binding> {
  const requestHash = sha256Hex(canonicalJson(input));
  const replay = async (query: Query): Promise<Binding | null> => {
    if (idempotencyKey === null) return null;
    const [record] = await query.select().from(idempotencyKeys).where(and(
      eq(idempotencyKeys.userId, userId), eq(idempotencyKeys.operation, 'binding.create'),
      eq(idempotencyKeys.idempotencyKey, idempotencyKey),
    )).limit(1);
    if (!record) return null;
    if (record.requestHash !== requestHash) throw new AppError(409, 'IDEMPOTENCY_REPLAY', 'Idempotency key was used for another request.', null);
    return bindingSchema.parse(record.response);
  };
  const previous = await replay(db);
  if (previous) return previous;
  assertTargets(input.targets);
  if (input.generation !== '0') throw generationConflict('0');
  const asset = await ownedAsset(userId, input.assetId);
  if (!asset) throw notFound('Asset not found.');
  assertServerInstallable(asset);
  if (input.projectId !== null && !(await ownedProject(userId, input.projectId))) throw notFound('Project not found.');
  const resolvedRevisionId = await resolveSelector(userId, asset, input.revisionSelector);
  try { return await db.transaction(async (tx) => {
    const [row] = await tx
      .insert(bindings)
      .values({
        userId,
        assetId: input.assetId,
        scope: input.scope,
        projectId: input.projectId,
        targets: input.targets,
        revisionSelector: input.revisionSelector,
        enabled: input.enabled,
        generation: '1',
        requiredSemantics: input.requiredSemantics,
        resolvedRevisionId,
      })
      .returning();
    if (!row) throw new AppError(500, 'INTERNAL', 'Could not create binding.', null);
    await appendSync(tx, userId, {
      resource: 'binding',
      resourceId: row.id,
      revisionId: row.resolvedRevisionId,
      op: 'upsert',
    });
    const result = toBinding(row);
    if (idempotencyKey !== null) await tx.insert(idempotencyKeys).values({
      userId, operation: 'binding.create', idempotencyKey, requestHash, response: result,
    });
    return result;
  }); } catch (error) {
    if (idempotencyKey !== null && isUniqueViolation(error)) {
      const result = await replay(db);
      if (result) return result;
    }
    throw error;
  }
}

export async function getBinding(userId: string, id: string): Promise<Binding> {
  const [row] = await db
    .select()
    .from(bindings)
    .where(and(eq(bindings.id, id), eq(bindings.userId, userId)))
    .limit(1);
  if (!row) throw notFound('Binding not found.');
  return toBinding(row);
}

export async function patchBinding(userId: string, id: string, input: PatchBinding): Promise<Binding> {
  if (input.targets) assertTargets(input.targets);
  return db.transaction(async (tx) => {
    const [existing] = await tx
      .select()
      .from(bindings)
      .where(and(eq(bindings.id, id), eq(bindings.userId, userId)))
      .for('update');
    if (!existing) throw notFound('Binding not found.');
    if (existing.tombstonedAt) throw new AppError(409, 'CONFLICT', 'Binding is tombstoned.', null);
    if (existing.generation !== input.baseGeneration) throw generationConflict(existing.generation);
    const nextSelector = input.revisionSelector ?? revisionSelectorSchema.parse(existing.revisionSelector);
    const nextScope = input.scope ?? existing.scope;
    const nextProjectId = input.projectId === undefined ? existing.projectId : input.projectId;
    const nextTargets = input.targets ?? (existing.targets as PatchBinding['targets']);
    const nextEnabled = input.enabled ?? existing.enabled;
    const nextSemantics = input.requiredSemantics === undefined ? existing.requiredSemantics : input.requiredSemantics;
    const asset = await ownedAsset(userId, existing.assetId);
    if (!asset) throw notFound('Asset not found.');
    assertServerInstallable(asset);
    if (nextProjectId !== null && !(await ownedProject(userId, nextProjectId))) throw notFound('Project not found.');
    const onlyDisabling = input.enabled === false && Object.keys(input).every(key => key === 'baseGeneration' || key === 'enabled');
    const resolvedRevisionId = onlyDisabling ? existing.resolvedRevisionId : await resolveSelector(userId, asset, nextSelector);
    const changed =
      canonicalJson({
        scope: existing.scope,
        projectId: existing.projectId,
        targets: existing.targets,
        revisionSelector: existing.revisionSelector,
        enabled: existing.enabled,
        requiredSemantics: existing.requiredSemantics,
      }) !==
      canonicalJson({
        scope: nextScope,
        projectId: nextProjectId,
        targets: nextTargets,
        revisionSelector: nextSelector,
        enabled: nextEnabled,
        requiredSemantics: nextSemantics,
      });
    if (!changed) throw new AppError(400, 'VALIDATION', 'Request validation failed.', [{ path: [], message: 'No deployment field changed.' }]);
    const generation = incrementDecimal(existing.generation);
    const [row] = await tx
      .update(bindings)
      .set({
        scope: nextScope,
        projectId: nextProjectId,
        targets: nextTargets,
        revisionSelector: nextSelector,
        enabled: nextEnabled,
        requiredSemantics: nextSemantics,
        resolvedRevisionId,
        generation,
        updatedAt: new Date(),
      })
      .where(eq(bindings.id, existing.id))
      .returning();
    if (!row) throw new AppError(500, 'INTERNAL', 'Could not update binding.', null);
    bindingSchema.parse(toBinding(row));
    await appendSync(tx, userId, { resource: 'binding', resourceId: row.id, revisionId: row.resolvedRevisionId, op: 'upsert' });
    return toBinding(row);
  });
}

export async function tombstoneBinding(userId: string, id: string, baseGeneration?: string): Promise<Binding> {
  return db.transaction(async (tx) => {
    const [existing] = await tx
      .select()
      .from(bindings)
      .where(and(eq(bindings.id, id), eq(bindings.userId, userId)))
      .for('update');
    if (!existing) throw notFound('Binding not found.');
    if (baseGeneration !== undefined && existing.generation !== baseGeneration) throw generationConflict(existing.generation);
    if (existing.tombstonedAt) return toBinding(existing);
    const [row] = await tx
      .update(bindings)
      .set({
        enabled: false,
        tombstonedAt: new Date(),
        generation: incrementDecimal(existing.generation),
        updatedAt: new Date(),
      })
      .where(eq(bindings.id, existing.id))
      .returning();
    if (!row) throw new AppError(500, 'INTERNAL', 'Could not tombstone binding.', null);
    await appendSync(tx, userId, { resource: 'binding', resourceId: row.id, revisionId: row.resolvedRevisionId, op: 'upsert' });
    return toBinding(row);
  });
}

export async function putSubscription(
  userId: string,
  deviceId: string,
  bindingId: string,
  input: SubscriptionRequest,
): Promise<DeviceSubscription> {
  // UUID columns and arrays canonicalize case; normalize request identities before persistence.
  input = { ...input, localInstanceIds: input.localInstanceIds.map((id) => id.toLowerCase()) };
  const device = await getOwnedDevice(userId, deviceId);
  if (!device) throw notFound('Device not found.');
  if (input.enabled && input.localInstanceIds.length === 0) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [
      { path: ['localInstanceIds'], message: 'enabled subscription needs a local instance' },
    ]);
  }
  return db.transaction(async (tx) => {
    const [binding] = await tx.select().from(bindings).where(and(eq(bindings.id, bindingId), eq(bindings.userId, userId))).for('update');
    if (!binding) throw notFound('Binding not found.');
    const [existing] = await tx
      .select()
      .from(deviceSubscriptions)
      .where(and(eq(deviceSubscriptions.deviceId, deviceId), eq(deviceSubscriptions.bindingId, binding.id)))
      .for('update');
    if (binding.tombstonedAt && (!existing || input.enabled)) throw new AppError(409, 'CONFLICT', 'Binding is tombstoned.', null);
    if (!existing) {
      if (input.baseGeneration !== '0') throw generationConflict('0');
      const [row] = await tx
        .insert(deviceSubscriptions)
        .values({
          userId,
          deviceId,
          bindingId,
          localInstanceIds: input.localInstanceIds,
          enabled: input.tombstone ? false : input.enabled,
          generation: '1',
          tombstonedAt: input.tombstone ? new Date() : null,
        })
        .returning();
      if (!row) throw new AppError(500, 'INTERNAL', 'Could not save subscription.', null);
      await appendSync(tx, userId, {
        resource: 'deviceSubscription',
        resourceId: row.id,
        revisionId: null,
        op: 'upsert',
      });
      return toSubscription(row);
    }
    if (existing.userId !== userId) throw notFound('Subscription not found.');
    if (existing.generation !== input.baseGeneration) throw generationConflict(existing.generation);
    if (existing.tombstonedAt) throw new AppError(409, 'CONFLICT', 'Subscription is tombstoned.', null);
    const [row] = await tx
      .update(deviceSubscriptions)
      .set({
        localInstanceIds: input.localInstanceIds,
        enabled: input.tombstone ? false : input.enabled,
        tombstonedAt: input.tombstone ? new Date() : null,
        generation: incrementDecimal(existing.generation),
        updatedAt: new Date(),
      })
      .where(eq(deviceSubscriptions.id, existing.id))
      .returning();
    if (!row) throw new AppError(500, 'INTERNAL', 'Could not save subscription.', null);
    await appendSync(tx, userId, { resource: 'deviceSubscription', resourceId: row.id, revisionId: null, op: 'upsert' });
    return toSubscription(row);
  });
}

export async function putAgentProfile(userId: string, deviceId: string, profileId: string, input: ProfileRequest): Promise<z.infer<typeof agentProfileSchema>> {
  const device = await getOwnedDevice(userId, deviceId);
  if (!device) throw notFound('Device not found.');
  if (nativeEntryIssue(input.surface)) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [
      { path: ['surface'], message: 'surface must be a logical label, not a filesystem path' },
    ]);
  }
  return db.transaction(async (tx) => {
    const [existing] = await tx
      .select()
      .from(agentProfiles)
      .where(and(eq(agentProfiles.id, profileId), eq(agentProfiles.userId, userId)))
      .for('update');
    if (!existing) {
      if (input.baseGeneration !== '0') throw generationConflict('0');
      const [row] = await tx
        .insert(agentProfiles)
        .values({
          id: profileId,
          userId,
          deviceId,
          product: input.product,
          surface: input.surface,
          version: input.version,
          adapterVersion: input.adapterVersion,
          generation: '1',
          support: input.support,
          evidence: input.evidence,
          runtimeVerified: input.runtimeVerified,
          capabilitiesDigest: input.capabilitiesDigest,
        })
        .returning();
      if (!row) throw new AppError(500, 'INTERNAL', 'Could not save agent profile.', null);
      await appendSync(tx, userId, { resource: 'agentProfile', resourceId: row.id, revisionId: null, op: 'upsert' });
      return toProfile(row);
    }
    if (existing.deviceId !== deviceId) throw notFound('Agent profile not found.');
    if (existing.generation !== input.baseGeneration) throw generationConflict(existing.generation);
    const generation = incrementDecimal(existing.generation);
    const [row] = await tx
      .update(agentProfiles)
      .set({
        product: input.product,
        surface: input.surface,
        version: input.version,
        adapterVersion: input.adapterVersion,
        generation,
        support: input.support,
        evidence: input.evidence,
        runtimeVerified: input.runtimeVerified,
        capabilitiesDigest: input.capabilitiesDigest,
        updatedAt: new Date(),
      })
      .where(eq(agentProfiles.id, existing.id))
      .returning();
    if (!row) throw new AppError(500, 'INTERNAL', 'Could not save agent profile.', null);
    await appendSync(tx, userId, { resource: 'agentProfile', resourceId: row.id, revisionId: null, op: 'upsert' });
    return toProfile(row);
  });
}

export async function createDeploymentPlan(userId: string, input: PlanRequest, now = new Date()): Promise<DeploymentPlan> {
  // Normalize before hashing: PostgreSQL uuid returns lowercase, unlike Swift UUID().uuidString.
  input = { ...input, deviceId: input.deviceId.toLowerCase(), localInstanceId: input.localInstanceId.toLowerCase() };
  const pathIssue = targetGroupIdIssue(input.targetGroupId);
  if (pathIssue) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [{ path: ['targetGroupId'], message: pathIssue }]);
  }
  const device = await getOwnedDevice(userId, input.deviceId);
  if (!device) throw notFound('Device not found.');
  return db.transaction(async (tx) => {
    const built = await buildGroup(tx, userId, input, {
      planId: randomUUID(),
      operationId: randomUUID(),
      expiresAt: new Date(now.getTime() + PLAN_TTL_MS).toISOString(),
    });
    if (!built.ok) throw planFailure(built.failure);
    const [prior] = await tx
      .select()
      .from(deploymentPlans)
      .where(
        and(
          eq(deploymentPlans.userId, userId),
          eq(deploymentPlans.deviceId, input.deviceId),
          eq(deploymentPlans.targetGroupId, input.targetGroupId),
        ),
      )
      .orderBy(desc(deploymentPlans.createdAt))
      .limit(1);
    if (prior && (prior.logicalRoot !== input.logicalPath.root || prior.relativePath !== input.logicalPath.relativePath)) {
      throw new AppError(409, 'CONFLICT', 'targetGroupId is already used for a different logical path.', null);
    }
    const plan = built.plan;
    const [row] = await tx
      .insert(deploymentPlans)
      .values({
        id: plan.id,
        userId,
        deviceId: plan.deviceId,
        localInstanceId: plan.localInstanceId,
        planDigest: plan.planDigest,
        expiresAt: new Date(plan.expiresAt),
        ownerSetDigest: plan.ownerSetDigest,
        ownerSet: plan.ownerSet,
        targetGroupId: plan.targetGroupId,
        logicalRoot: input.logicalPath.root,
        relativePath: input.logicalPath.relativePath,
        localMappingGeneration: plan.localMappingGeneration,
        rootIdentityDigest: plan.rootIdentityDigest,
        generations: plan.generations,
        capabilitySnapshotDigest: plan.capabilitySnapshotDigest,
        operations: plan.operations,
        diagnostics: plan.diagnostics,
        executionProfiles: built.profiles,
        discoveredReaders: input.discoveredReaders,
        outputDigest: built.outputDigest,
      })
      .returning();
    if (!row) throw new AppError(500, 'INTERNAL', 'Could not store the deployment plan.', null);
    await appendSync(tx, userId, { resource: 'deploymentPlan', resourceId: row.id, revisionId: null, op: 'upsert' });
    return toPlan(row);
  });
}

export async function getDeploymentPlan(userId: string, id: string): Promise<DeploymentPlan> {
  const row = await ownedPlan(db, userId, id);
  return toPlan(row);
}

export async function executionProfilesForPlan(userId: string, id: string): Promise<ExecutionProfile[]> {
  const row = await ownedPlan(db, userId, id);
  return readExecutionProfiles(row.executionProfiles);
}

export async function beginDeployment(
  userId: string,
  planId: string,
  input: BeginDeploymentRequest,
  idempotencyKey: string,
  now = new Date(),
): Promise<BeginDeploymentResponse> {
  const requestHash = sha256Hex(canonicalJson({ planId, input }));
  try {
    return await db.transaction((tx) => beginInTransaction(tx, userId, planId, input, idempotencyKey, requestHash, now));
  } catch (error) {
    if (!isUniqueViolation(error)) throw error;
    return replayBegin(userId, idempotencyKey, requestHash);
  }
}

export async function recordDeploymentReceipt(
  userId: string,
  planId: string,
  input: DeploymentReceipt,
  idempotencyKey: string,
): Promise<DeploymentReceipt> {
  if (input.planId !== planId) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [{ path: ['planId'], message: 'planId does not match the route' }]);
  }
  const requestHash = sha256Hex(canonicalJson(input));
  try {
    return await db.transaction((tx) => receiptInTransaction(tx, userId, planId, input, idempotencyKey, requestHash));
  } catch (error) {
    if (!isUniqueViolation(error)) throw error;
    return replayReceipt(userId, idempotencyKey, requestHash);
  }
}

export async function getDesiredState(userId: string, deviceId: string): Promise<DesiredState> {
  const device = await getOwnedDevice(userId, deviceId);
  if (!device) throw notFound('Device not found.');
  const bundle = await loadBundle(db, userId, deviceId);
  const subscriptionIds = new Set(bundle.subscriptions.map((row) => row.bindingId));
  const bindingRows = bundle.bindings.filter((row) => subscriptionIds.has(row.id));
  const revisionIds = new Set(bindingRows.map((row) => row.resolvedRevisionId).filter((id): id is string => id !== null));
  const [counter] = await db.select().from(syncCounters).where(eq(syncCounters.userId, userId)).limit(1);
  return desiredStateSchema.parse({
    deviceId,
    cursor: counter?.cursor ?? '0',
    generatedAt: new Date().toISOString(),
    bindings: bindingRows.map((row) => toBinding(row)),
    subscriptions: bundle.subscriptions.map((row) => toSubscription(row)),
    deviceProjects: bundle.deviceProjects.map((row) => toDeviceProject(row)),
    agentProfiles: bundle.profiles.map((row) => toProfile(row)),
    artifacts: bundle.artifacts.filter((row) => revisionIds.has(row.revisionId)).map((row) => toArtifact(row)),
  });
}

export async function getSyncPage(userId: string, since: string): Promise<SyncPage> {
  const [counter] = await db.select().from(syncCounters).where(eq(syncCounters.userId, userId)).limit(1);
  const current = counter?.cursor ?? '0';
  const [oldest] = await db
    .select({ sequence: syncChanges.sequence })
    .from(syncChanges)
    .where(eq(syncChanges.userId, userId))
    .orderBy(sql`${syncChanges.sequence}::numeric`)
    .limit(1);
  if (!syncSinceValid(current, since, oldest?.sequence ?? null)) {
    return syncPageSchema.parse({ cursor: current, resetRequired: true, more: false, changes: [] });
  }
  const rows = await db
    .select()
    .from(syncChanges)
    .where(and(eq(syncChanges.userId, userId), sql`${syncChanges.sequence}::numeric > ${since}::numeric`))
    .orderBy(sql`${syncChanges.sequence}::numeric`)
    .limit(101);
  const page = rows.slice(0, 100);
  const last = page[page.length - 1];
  return syncPageSchema.parse({
    cursor: last ? last.sequence : current,
    resetRequired: false,
    more: rows.length > 100,
    changes: page.map((row) => ({
      sequence: row.sequence,
      resource: row.resource,
      resourceId: row.resourceId,
      revisionId: row.revisionId,
      op: row.op,
      occurredAt: toIso(row.occurredAt),
    })),
  });
}

async function beginInTransaction(
  tx: DbTx,
  userId: string,
  planId: string,
  input: BeginDeploymentRequest,
  idempotencyKey: string,
  requestHash: string,
  now: Date,
): Promise<BeginDeploymentResponse> {
  const plan = await ownedPlan(tx, userId, planId, true);
  const [attempt] = await tx
    .select()
    .from(deploymentAttempts)
    .where(and(eq(deploymentAttempts.userId, userId), eq(deploymentAttempts.idempotencyKey, idempotencyKey)))
    .for('update');
  if (attempt && attempt.planId !== plan.id) {
    throw new AppError(409, 'IDEMPOTENCY_REPLAY', 'Idempotency key was already used for a different request.', null);
  }
  const frozen = frozenView(plan);
  const current = await currentView(tx, userId, plan);
  const decision = assessBegin({
    now: now.toISOString(),
    planExpiresAt: toIso(plan.expiresAt),
    frozen,
    request: { ...beginView(input, frozen.outputDigest), requestHash },
    current,
    attempt: attempt
      ? { requestHash: attempt.requestHash, writingStarted: attempt.writingStarted, startBefore: toIso(attempt.startBefore) }
      : null,
  });
  if (decision.action === 'reject') {
    throw new AppError(
      409,
      decision.code,
      decision.code === 'IDEMPOTENCY_REPLAY'
        ? 'Idempotency key was already used for a different request.'
        : 'The plan no longer matches the current generations or owner snapshot.',
      null,
    );
  }
  if (decision.action === 'replay') {
    if (!attempt) throw new AppError(500, 'INTERNAL', 'Attempt replay is missing.', null);
    return beginDeploymentResponseSchema.parse(attempt.response);
  }
  const startBefore = new Date(now.getTime() + ATTEMPT_TTL_MS);
  const response = beginDeploymentResponseSchema.parse({
    attemptId: randomUUID(),
    planId: plan.id,
    acceptedGenerationSnapshot: generationSnapshotSchema.parse(plan.generations),
    startBefore: startBefore.toISOString(),
    phase: 'queued',
  });
  await tx.insert(deploymentAttempts).values({
    id: response.attemptId,
    userId,
    planId: plan.id,
    deviceId: plan.deviceId,
    idempotencyKey,
    requestHash,
    acceptedGenerations: response.acceptedGenerationSnapshot,
    startBefore,
    phase: 'queued',
    writingStarted: false,
    response,
  });
  return response;
}

async function receiptInTransaction(
  tx: DbTx,
  userId: string,
  planId: string,
  input: DeploymentReceipt,
  idempotencyKey: string,
  requestHash: string,
): Promise<DeploymentReceipt> {
  const plan = await ownedPlan(tx, userId, planId, true);
  const [attempt] = await tx
    .select()
    .from(deploymentAttempts)
    .where(and(eq(deploymentAttempts.id, input.attemptId), eq(deploymentAttempts.userId, userId)))
    .for('update');
  if (!attempt || attempt.planId !== plan.id) throw notFound('Deployment attempt not found.');
  const [existing] = await tx
    .select()
    .from(deploymentReceipts)
    .where(and(eq(deploymentReceipts.userId, userId), eq(deploymentReceipts.idempotencyKey, idempotencyKey)))
    .for('update');
  if (existing) {
    if (existing.requestHash !== requestHash) {
      throw new AppError(409, 'IDEMPOTENCY_REPLAY', 'Idempotency key was already used for a different request.', null);
    }
    return deploymentReceiptSchema.parse(existing.body);
  }
  const operations = toPlan(plan).operations;
  if (!operations.some((operation) => operation.id === input.operationId)) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [{ path: ['operationId'], message: 'operation is not on the plan' }]);
  }
  if (input.groupId !== plan.targetGroupId || input.ownerSetDigest !== plan.ownerSetDigest) {
    throw new AppError(409, 'STALE_PLAN', 'Receipt does not match the frozen owner snapshot.', null);
  }
  const [row] = await tx
    .insert(deploymentReceipts)
    .values({
      id: input.id,
      userId,
      planId: plan.id,
      operationId: input.operationId,
      attemptId: attempt.id,
      idempotencyKey,
      requestHash,
      phase: input.phase,
      groupId: input.groupId,
      ownerSetDigest: input.ownerSetDigest,
      outputDigest: input.outputDigest,
      body: input,
      appliedAt: new Date(input.appliedAt),
    })
    .returning();
  if (!row) throw new AppError(500, 'INTERNAL', 'Could not store the receipt.', null);
  if (receiptMarksWritingStarted(input.phase)) {
    await tx
      .update(deploymentAttempts)
      .set({ writingStarted: true })
      .where(and(eq(deploymentAttempts.id, attempt.id), eq(deploymentAttempts.writingStarted, false)));
  }
  if (receiptAdvancesObserved(input.phase)) {
    const owners = zArray(ownerSetMemberSchema, plan.ownerSet);
    for (const owner of owners) {
      await foldOwner(tx, plan, attempt.id, row.id, owner, input);
    }
  }
  await appendSync(tx, userId, { resource: 'deploymentReceipt', resourceId: row.id, revisionId: null, op: 'upsert' });
  return deploymentReceiptSchema.parse(row.body);
}

async function foldOwner(
  tx: DbTx,
  plan: DeploymentPlanRow,
  attemptId: string,
  receiptId: string,
  owner: { ownerId: string; generation: string; resolvedRevisionId: string; digest: string },
  input: DeploymentReceipt,
): Promise<void> {
  const [current] = await tx
    .select()
    .from(ownerObservations)
    .where(
      and(
        eq(ownerObservations.deviceId, plan.deviceId),
        eq(ownerObservations.targetGroupId, plan.targetGroupId),
        eq(ownerObservations.ownerId, owner.ownerId),
      ),
    )
    .for('update');
  const incoming: ObservedMark = {
    generation: owner.generation,
    resolvedRevisionId: owner.resolvedRevisionId,
    digest: owner.digest,
    appliedAt: input.appliedAt,
    planId: plan.id,
  };
  const folded = foldObserved(current ? markOf(current) : null, incoming);
  if (current && folded.resolvedRevisionId === current.observedRevisionId && folded.generation === current.observedGeneration && folded.appliedAt === toIso(current.appliedAt)) {
    return;
  }
  const values = {
    userId: plan.userId,
    deviceId: plan.deviceId,
    targetGroupId: plan.targetGroupId,
    ownerId: owner.ownerId,
    observedRevisionId: folded.resolvedRevisionId,
    observedDigest: folded.digest,
    observedGeneration: folded.generation,
    planId: folded.planId,
    attemptId: folded === incoming ? attemptId : current?.attemptId ?? attemptId,
    receiptId: folded === incoming ? receiptId : current?.receiptId ?? receiptId,
    appliedAt: new Date(folded.appliedAt),
    managementState: input.managementState,
    discoveryState: input.discoveryState,
    discoverySource: input.discoverySource,
    runtimeState: input.runtimeState,
  };
  if (!current) {
    await tx.insert(ownerObservations).values(values);
    return;
  }
  await tx
    .update(ownerObservations)
    .set(values)
    .where(
      and(
        eq(ownerObservations.deviceId, plan.deviceId),
        eq(ownerObservations.targetGroupId, plan.targetGroupId),
        eq(ownerObservations.ownerId, owner.ownerId),
      ),
    );
}

async function currentView(tx: DbTx, userId: string, plan: DeploymentPlanRow) {
  const operation = toPlan(plan).operations[0];
  if (!operation) throw new AppError(500, 'INTERNAL', 'Stored plan has no operation.', null);
  const readers = Array.isArray(plan.discoveredReaders) ? plan.discoveredReaders.filter((item): item is string => typeof item === 'string') : [];
  const built = await buildGroup(
    tx,
    userId,
    {
      deviceId: plan.deviceId,
      localInstanceId: plan.localInstanceId,
      targetGroupId: plan.targetGroupId,
      logicalPath: { root: plan.logicalRoot as PlanRequest['logicalPath']['root'], relativePath: plan.relativePath },
      expectedExistingState: operation.expectedExistingState,
      localMappingGeneration: plan.localMappingGeneration,
      rootIdentityDigest: plan.rootIdentityDigest,
      discoveredReaders: readers,
    },
    { planId: plan.id, operationId: operation.id, expiresAt: toIso(plan.expiresAt) },
  );
  if (!built.ok) {
    return {
      planDigest: '0'.repeat(64),
      ownerSetDigest: '0'.repeat(64),
      generations: generationSnapshotSchema.parse(plan.generations),
      localMappingGeneration: plan.localMappingGeneration,
      rootIdentityDigest: plan.rootIdentityDigest,
      outputDigest: plan.outputDigest,
    };
  }
  return {
    planDigest: built.plan.planDigest,
    ownerSetDigest: built.plan.ownerSetDigest,
    generations: built.plan.generations,
    localMappingGeneration: built.plan.localMappingGeneration,
    rootIdentityDigest: built.plan.rootIdentityDigest,
    outputDigest: built.outputDigest,
  };
}

function frozenView(plan: DeploymentPlanRow) {
  return {
    planDigest: plan.planDigest,
    ownerSetDigest: plan.ownerSetDigest,
    generations: generationSnapshotSchema.parse(plan.generations),
    localMappingGeneration: plan.localMappingGeneration,
    rootIdentityDigest: plan.rootIdentityDigest,
    outputDigest: plan.outputDigest,
  };
}

function beginView(input: BeginDeploymentRequest, outputDigest: string | null) {
  return {
    planDigest: input.planDigest,
    ownerSetDigest: input.ownerSetDigest,
    generations: input.generations,
    localMappingGeneration: input.localMappingGeneration,
    rootIdentityDigest: input.rootIdentityDigest,
    outputDigest,
  };
}

async function buildGroup(
  tx: Query,
  userId: string,
  input: PlanRequest,
  ids: { planId: string; operationId: string; expiresAt: string },
): Promise<{ ok: true; plan: DeploymentPlan; profiles: ExecutionProfile[]; outputDigest: string | null } | { ok: false; failure: PlanFailure }> {
  const bundle = await loadBundle(tx, userId, input.deviceId);
  const owners = collectOwners(bundle, input.logicalPath, input.localInstanceId);
  const profiles = executionProfiles(owners, input.logicalPath.root);
  const generations = snapshotFor(owners, bundle);
  const group: PlanGroupInput = {
    assetKind: owners[0]?.assetKind ?? 'skill',
    logicalPath: input.logicalPath,
    owners: owners.map((owner) => owner.planOwner),
    expectedExistingState: input.expectedExistingState,
    discoveredReaders: input.discoveredReaders,
    requestedProducts: profiles.map((profile) => profile.product),
    capabilitySnapshotDigest: sha256Hex(
      canonicalJson(
        bundle.profiles
          .map((row) => ({
            id: row.id,
            generation: row.generation,
            product: row.product,
            surface: row.surface,
            version: row.version,
            adapterVersion: row.adapterVersion,
            capabilitiesDigest: row.capabilitiesDigest,
          }))
          .sort((left, right) => (left.id < right.id ? -1 : left.id > right.id ? 1 : 0)),
      ),
    ),
    localMappingGeneration: input.localMappingGeneration,
    rootIdentityDigest: input.rootIdentityDigest,
    generations,
    deviceId: input.deviceId,
    localInstanceId: input.localInstanceId,
    targetGroupId: input.targetGroupId,
    expiresAt: ids.expiresAt,
    operationId: ids.operationId,
    planId: ids.planId,
    localDebug: localDebugDeployment(),
  };
  const planned = planPhysicalGroup(group);
  if (!planned.ok) return { ok: false, failure: planned };
  return { ok: true, plan: planned.plan, profiles, outputDigest: planned.outputDigest };
}

function collectOwners(
  bundle: Bundle,
  logicalPath: { root: string; relativePath: string },
  localInstanceId: string,
): { planOwner: PlanOwnerInput; assetKind: string; products: string[] }[] {
  const bindingsById = new Map(bundle.bindings.map((row) => [row.id, row]));
  const assetsById = new Map(bundle.assets.map((row) => [row.id, row]));
  const revisionsById = new Map(bundle.revisions.map((row) => [row.id, row]));
  const collected = [];
  for (const subscription of bundle.subscriptions) {
    if (!subscription.enabled || subscription.tombstonedAt || !subscription.localInstanceIds.some((id) => id.toLowerCase() === localInstanceId.toLowerCase())) continue;
    const binding = bindingsById.get(subscription.bindingId);
    if (!binding || !binding.enabled || binding.tombstonedAt) continue;
    const asset = assetsById.get(binding.assetId);
    if (!asset) continue;
    if (binding.scope === 'project') {
      const projectId = binding.projectId;
      if (!projectId) continue;
      const mapped = bundle.deviceProjects.some(
        (row) => row.projectId === projectId && row.localInstanceId.toLowerCase() === localInstanceId.toLowerCase(),
      );
      if (!mapped) continue;
    }
    const targets = zArray(storedTargetSchema, binding.targets);
    const slot = codexSlot(asset.kind, revisionsById.get(binding.resolvedRevisionId ?? '')?.content);
    // Old entries describe the original shared package/link/manifest protocol.
    // New explicit native-directory entries contribute only to their actual root.
    const legacyProducts = targets.filter((target) => target.nativeEntry !== NATIVE_SKILL_DIRECTORY_ENTRY).map((target) => target.product);
    const products = new Set<string>();
    if (legacyProducts.length > 0 && coversPath(asset.kind, binding.scope, asset.slug, legacyProducts, slot, logicalPath, false)) {
      for (const product of legacyProducts) products.add(product);
    }
    for (const target of targets.filter((target) => target.nativeEntry === NATIVE_SKILL_DIRECTORY_ENTRY)) {
      if (coversPath(asset.kind, binding.scope, asset.slug, [target.product], slot, logicalPath, true)) products.add(target.product);
    }
    if (products.size === 0) continue;
    assertServerInstallable(asset);
    const revision = binding.resolvedRevisionId ? revisionsById.get(binding.resolvedRevisionId) ?? null : null;
    const artifact = revision ? newestArtifact(bundle.artifacts, revision.id) : null;
    const ready = revision !== null && revision.sourceObjectKey !== null && PUBLISHED_SOURCE.test(revision.sourceObjectKey);
    const required = requiredFor(binding.requiredSemantics, revision?.content, asset.kind);
    collected.push({
      assetKind: asset.kind,
      products: [...products],
      planOwner: {
        ownerId: binding.id,
        generation: binding.generation,
        resolvedRevisionId: revision?.id ?? '00000000-0000-4000-8000-000000000000',
        desiredDigest: artifact?.digest ?? null,
        semantics: semanticsText(required),
        requiredSemantics: required,
        sourceReady: ready,
        compiled: ready && artifact !== null,
        artifactId: artifact?.id ?? null,
        adapterDigest: ADAPTER_DIGEST,
        observedDigest: null,
      } satisfies PlanOwnerInput,
    });
  }
  return collected;
}

function coversPath(
  assetKind: string,
  scope: string,
  slug: string,
  products: readonly string[],
  slot: string | null,
  logicalPath: { root: string; relativePath: string },
  nativeDirectory: boolean,
): boolean {
  return logicalPaths(assetKind, scope, slug, products, slot, nativeDirectory).some(
    (path) => path.root === logicalPath.root && path.relativePath === logicalPath.relativePath,
  );
}

function logicalPaths(
  assetKind: string,
  scope: string,
  slug: string,
  products: readonly string[],
  slot: string | null,
  nativeDirectory: boolean,
): { root: string; relativePath: string }[] {
  const paths: { root: string; relativePath: string }[] = [];
  if (assetKind === 'skill' && nativeDirectory) {
    for (const product of products) {
      let root: string | null = null;
      if (product === 'claude') root = scope === 'project' ? 'claudeProjectSkills' : 'claudeUserSkills';
      else if (product === 'antigravity' && scope === 'user') root = 'antigravityUserSkills';
      else if (product === 'codex' || product === 'grok' || (product === 'antigravity' && scope === 'project')) root = scope === 'project' ? 'agentsProjectSkills' : 'agentsUserSkills';
      else {
        const agent = additionalSkillAgent(product);
        if (agent) root = scope === 'project' ? agent.projectRoot : agent.userRoot;
      }
      if (root) paths.push({ root, relativePath: slug });
    }
    return paths;
  }
  if (assetKind === 'skill') {
    paths.push({ root: scope === 'project' ? 'agentsProjectSkills' : 'agentsUserSkills', relativePath: slug });
    if (products.includes('claude')) {
      paths.push({ root: scope === 'project' ? 'claudeProjectSkillLink' : 'claudeUserSkillLink', relativePath: slug });
    }
    if (products.includes('antigravity') && scope === 'user') {
      paths.push({ root: 'antigravityUserSkillsManifest', relativePath: slug });
    }
  }
  if (assetKind === 'command') {
    for (const product of products) {
      const root =
        product === 'claude'
          ? scope === 'project'
            ? 'claudeProjectCommands'
            : 'claudeUserCommands'
          : product === 'grok'
            ? scope === 'project'
              ? 'grokProjectCommands'
              : 'grokUserCommands'
            : null;
      if (root) paths.push({ root, relativePath: `${slug}.md` });
      if (product === 'codex' && slot !== null) {
        paths.push({ root: scope === 'project' ? 'codexProjectPresetSlot' : 'codexUserPresetSlot', relativePath: slot });
      }
    }
  }
  if (assetKind === 'rule') {
    for (const product of products) {
      const root =
        product === 'claude'
          ? scope === 'project'
            ? 'claudeProjectRules'
            : 'claudeUserRules'
          : product === 'grok'
            ? scope === 'project'
              ? 'grokProjectRules'
              : 'grokUserRules'
            : product === 'antigravity'
              ? scope === 'project'
                ? 'antigravityProjectRules'
                : 'antigravityUserRules'
              : null;
      if (root) paths.push({ root, relativePath: `${slug}.md` });
    }
  }
  return paths;
}

function executionProfiles(
  owners: { products: string[]; assetKind: string }[],
  root: string,
): ExecutionProfile[] {
  const profiles = new Map<string, ExecutionProfile>();
  for (const owner of owners) {
    for (const product of owner.products) profiles.set(`${product}:${owner.assetKind}`, { product, assetKind: owner.assetKind });
    for (const product of automaticReaders(root)) {
      const assetKind = owners[0]?.assetKind ?? 'skill';
      profiles.set(`${product}:${assetKind}`, { product, assetKind });
    }
  }
  return [...profiles.values()].sort((left, right) => (left.product < right.product ? -1 : left.product > right.product ? 1 : 0));
}

function snapshotFor(owners: { planOwner: PlanOwnerInput }[], bundle: Bundle): GenerationSnapshot {
  const ownerIds = new Set(owners.map((owner) => owner.planOwner.ownerId));
  const byId = <T extends { id: string }>(rows: T[]) => [...rows].sort((left, right) => (left.id < right.id ? -1 : left.id > right.id ? 1 : 0));
  return {
    bindings: byId(bundle.bindings.filter((row) => ownerIds.has(row.id)).map((row) => ({ id: row.id, generation: row.generation }))),
    subscriptions: byId(
      bundle.subscriptions
        .filter((row) => ownerIds.has(row.bindingId) && row.enabled && row.tombstonedAt === null)
        .map((row) => ({ id: row.id, generation: row.generation })),
    ),
    deviceProjects: byId(bundle.deviceProjects.map((row) => ({ id: row.id, generation: row.generation }))),
    agentProfiles: byId(bundle.profiles.map((row) => ({ id: row.id, generation: row.generation }))),
  };
}

async function loadBundle(tx: Query, userId: string, deviceId: string): Promise<Bundle> {
  const subscriptions = await tx
    .select()
    .from(deviceSubscriptions)
    .where(and(eq(deviceSubscriptions.userId, userId), eq(deviceSubscriptions.deviceId, deviceId)));
  const bindingIds = subscriptions.map((row) => row.bindingId);
  const bindingRows =
    bindingIds.length === 0
      ? []
      : await tx.select().from(bindings).where(and(eq(bindings.userId, userId), inArray(bindings.id, bindingIds)));
  const assetIds = [...new Set(bindingRows.map((row) => row.assetId))];
  const assetRows =
    assetIds.length === 0 ? [] : await tx.select().from(assets).where(and(eq(assets.userId, userId), inArray(assets.id, assetIds)));
  const revisionIds = bindingRows.map((row) => row.resolvedRevisionId).filter((id): id is string => id !== null);
  const revisionRows =
    revisionIds.length === 0
      ? []
      : await tx.select().from(revisions).where(and(eq(revisions.userId, userId), inArray(revisions.id, revisionIds)));
  const artifactRows =
    revisionIds.length === 0
      ? []
      : await tx.select().from(artifacts).where(and(eq(artifacts.userId, userId), inArray(artifacts.revisionId, revisionIds)));
  const mapped = await tx
    .select()
    .from(deviceProjects)
    .where(and(eq(deviceProjects.userId, userId), eq(deviceProjects.deviceId, deviceId)));
  const profiles = await tx
    .select()
    .from(agentProfiles)
    .where(and(eq(agentProfiles.userId, userId), eq(agentProfiles.deviceId, deviceId)));
  return { subscriptions, bindings: bindingRows, assets: assetRows, revisions: revisionRows, artifacts: artifactRows, deviceProjects: mapped, profiles };
}

function requiredFor(bindingValue: unknown, content: unknown, assetKind: string): RequiredSemantics {
  if (bindingValue !== null && bindingValue !== undefined) return requiredSemanticsSchema.parse(bindingValue);
  if (assetKind === 'skill') {
    const parsed = skillContentSchema.safeParse(content);
    if (parsed.success) return parsed.data.requiredSemantics;
  }
  return { invocation: 'modelSelectable', toolAuthorization: false, subAgent: false, dynamicPreprocess: false };
}

function codexSlot(assetKind: string, content: unknown): string | null {
  if (assetKind !== 'command') return null;
  const parsed = commandContentSchema.safeParse(content);
  if (!parsed.success || parsed.data.codexPreset === null) return null;
  return String(parsed.data.codexPreset.slot);
}

function newestArtifact(rows: ArtifactRow[], revisionId: string): ArtifactRow | null {
  const matches = rows.filter((row) => row.revisionId === revisionId);
  matches.sort((left, right) => left.createdAt.getTime() - right.createdAt.getTime());
  return matches[matches.length - 1] ?? null;
}

const storedTargetSchema = {
  parse(value: unknown): { product: string; surface: string; nativeEntry: string } {
    if (value === null || typeof value !== 'object') throw new AppError(500, 'INTERNAL', 'Stored binding target is invalid.', null);
    const product = 'product' in value && typeof value.product === 'string' ? value.product : '';
    const surface = 'surface' in value && typeof value.surface === 'string' ? value.surface : '';
    const nativeEntry = 'nativeEntry' in value && typeof value.nativeEntry === 'string' ? value.nativeEntry : '';
    if (!product || !surface || !nativeEntry) throw new AppError(500, 'INTERNAL', 'Stored binding target is invalid.', null);
    return { product, surface, nativeEntry };
  },
};

function zArray<T>(schema: { parse: (value: unknown) => T }, value: unknown): T[] {
  if (!Array.isArray(value)) return [];
  return value.map((item) => schema.parse(item));
}

async function resolveSelector(
  userId: string,
  asset: AssetRow,
  selector: { kind: string; revisionId: string | null },
): Promise<string | null> {
  const parsed = revisionSelectorSchema.parse(selector);
  if (parsed.kind === 'pinned') {
    if (parsed.revisionId === null) throw new AppError(400, 'VALIDATION', 'Request validation failed.', null);
    const [revision] = await db
      .select({ id: revisions.id })
      .from(revisions)
      .where(and(eq(revisions.id, parsed.revisionId), eq(revisions.userId, userId), eq(revisions.assetId, asset.id)))
      .limit(1);
    if (!revision) throw new AppError(409, 'CONFLICT', 'Pinned revision does not belong to this asset.', null);
    return revision.id;
  }
  return asset.headRevisionId;
}

async function ownedPlan(tx: Query, userId: string, id: string, lock = false): Promise<DeploymentPlanRow> {
  const where = and(eq(deploymentPlans.id, id), eq(deploymentPlans.userId, userId));
  const rows = lock
    ? await tx.select().from(deploymentPlans).where(where).for('update')
    : await tx.select().from(deploymentPlans).where(where).limit(1);
  const row = rows[0];
  if (!row) throw notFound('Deployment plan not found.');
  return row;
}

async function ownedAsset(userId: string, id: string): Promise<AssetRow | undefined> {
  const [row] = await db.select().from(assets).where(and(eq(assets.id, id), eq(assets.userId, userId))).limit(1);
  return row;
}

async function ownedProject(userId: string, id: string) {
  const [row] = await db.select().from(projects).where(and(eq(projects.id, id), eq(projects.userId, userId))).limit(1);
  return row;
}

async function replayBegin(userId: string, idempotencyKey: string, requestHash: string): Promise<BeginDeploymentResponse> {
  const [attempt] = await db
    .select()
    .from(deploymentAttempts)
    .where(and(eq(deploymentAttempts.userId, userId), eq(deploymentAttempts.idempotencyKey, idempotencyKey)))
    .limit(1);
  if (!attempt || attempt.requestHash !== requestHash) {
    throw new AppError(409, 'IDEMPOTENCY_REPLAY', 'Idempotency key was already used for a different request.', null);
  }
  return beginDeploymentResponseSchema.parse(attempt.response);
}

async function replayReceipt(userId: string, idempotencyKey: string, requestHash: string): Promise<DeploymentReceipt> {
  const [row] = await db
    .select()
    .from(deploymentReceipts)
    .where(and(eq(deploymentReceipts.userId, userId), eq(deploymentReceipts.idempotencyKey, idempotencyKey)))
    .limit(1);
  if (!row || row.requestHash !== requestHash) {
    throw new AppError(409, 'IDEMPOTENCY_REPLAY', 'Idempotency key was already used for a different request.', null);
  }
  return deploymentReceiptSchema.parse(row.body);
}

function assertTargets(targets: readonly { nativeEntry: string }[]): void {
  targets.forEach((target, index) => {
    const issue = nativeEntryIssue(target.nativeEntry);
    if (issue) {
      throw new AppError(400, 'VALIDATION', 'Request validation failed.', [{ path: ['targets', index, 'nativeEntry'], message: issue }]);
    }
  });
}

function generationConflict(generation: string): AppError {
  return new AppError(409, 'CONFLICT', 'baseGeneration does not match.', { generation });
}

function planFailure(failure: PlanFailure): AppError {
  const message =
    failure.code === 'TARGET_PATH_CONFLICT'
      ? 'Desired content or required semantics differ. The current package was not overwritten.'
      : failure.code === 'PENDING_COMPILATION'
        ? 'Revision is not compiled or has no official source object. The installed package was not replaced.'
        : failure.code === 'CROSS_READER_SEMANTIC_GAP'
          ? 'Required semantics are not preserved for every effective reader.'
          : 'The target group has no effective owner.';
  return new AppError(409, failure.code, message, jsonDetails({ replacesPackage: false, diagnostics: failure.diagnostics }));
}

function jsonDetails(value: unknown): JsonValue {
  return JSON.parse(JSON.stringify(value)) as JsonValue;
}

function rejectNul(value: string, path: string): void {
  if (value.includes('\0')) {
    throw new AppError(400, 'VALIDATION', 'Request validation failed.', [{ path: [path], message: 'contains a null byte' }]);
  }
}

function markOf(row: typeof ownerObservations.$inferSelect): ObservedMark {
  return {
    generation: row.observedGeneration,
    resolvedRevisionId: row.observedRevisionId,
    digest: row.observedDigest,
    appliedAt: toIso(row.appliedAt),
    planId: row.planId,
  };
}

function toProject(row: typeof projects.$inferSelect): Project {
  return projectSchema.parse({
    id: row.id,
    name: row.name,
    repositoryHint: row.repositoryHint,
    createdAt: toIso(row.createdAt),
    updatedAt: toIso(row.updatedAt),
  });
}

function toDeviceProject(row: DeviceProjectRow): DeviceProject {
  return deviceProjectSchema.parse({
    id: row.id,
    deviceId: row.deviceId,
    projectId: row.projectId,
    localInstanceId: row.localInstanceId,
    generation: row.generation,
    createdAt: toIso(row.createdAt),
    updatedAt: toIso(row.updatedAt),
  });
}

export function toBinding(row: BindingRow): Binding {
  return bindingSchema.parse({
    id: row.id,
    assetId: row.assetId,
    scope: row.scope,
    projectId: row.projectId,
    targets: row.targets,
    revisionSelector: row.revisionSelector,
    enabled: row.tombstonedAt ? false : row.enabled,
    generation: row.generation,
    requiredSemantics: row.requiredSemantics,
    createdAt: toIso(row.createdAt),
    updatedAt: toIso(row.updatedAt),
  });
}

export function toSubscription(row: DeviceSubscriptionRow): DeviceSubscription {
  return deviceSubscriptionSchema.parse({
    id: row.id,
    deviceId: row.deviceId,
    bindingId: row.bindingId,
    localInstanceIds: row.localInstanceIds,
    enabled: row.enabled,
    generation: row.generation,
    tombstonedAt: row.tombstonedAt ? toIso(row.tombstonedAt) : null,
    updatedAt: toIso(row.updatedAt),
  });
}

function toProfile(row: AgentProfileRow) {
  return agentProfileSchema.parse({
    id: row.id,
    deviceId: row.deviceId,
    product: row.product,
    surface: row.surface,
    version: row.version,
    adapterVersion: row.adapterVersion,
    generation: row.generation,
    support: row.support,
    evidence: row.evidence,
    runtimeVerified: row.runtimeVerified,
    capabilitiesDigest: row.capabilitiesDigest,
    createdAt: toIso(row.createdAt),
    updatedAt: toIso(row.updatedAt),
  });
}

function toArtifact(row: ArtifactRow) {
  return artifactSchema.parse({
    id: row.id,
    revisionId: row.revisionId,
    adapterVersion: row.adapterVersion,
    profileKey: row.profileKey,
    digest: row.digest,
    objectKey: row.objectKey,
    createdAt: toIso(row.createdAt),
  });
}

function toPlan(row: DeploymentPlanRow): DeploymentPlan {
  return deploymentPlanSchema.parse({
    id: row.id,
    deviceId: row.deviceId,
    localInstanceId: row.localInstanceId,
    planDigest: row.planDigest,
    expiresAt: toIso(row.expiresAt),
    ownerSetDigest: row.ownerSetDigest,
    ownerSet: row.ownerSet,
    targetGroupId: row.targetGroupId,
    localMappingGeneration: row.localMappingGeneration,
    rootIdentityDigest: row.rootIdentityDigest,
    generations: row.generations,
    capabilitySnapshotDigest: row.capabilitySnapshotDigest,
    operations: row.operations,
    diagnostics: row.diagnostics,
  });
}
