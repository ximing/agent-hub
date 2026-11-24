import { randomUUID } from 'node:crypto';
import {
  beginDeploymentRequestSchema,
  bindingSchema,
  deploymentPlanSchema,
  deploymentReceiptSchema,
  deviceProjectSchema,
  deviceSubscriptionSchema,
  httpErrorBodySchema,
  projectSchema,
  revisionSchema,
  syncPageSchema,
  type BeginDeploymentRequest,
  type DeploymentPlan,
} from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import type { Pool } from 'pg';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { beginDeployment, recordDeploymentReceipt } from './deploy.service.js';

const password = 'test-password-1';
const D1 = '11'.repeat(32);
const D2 = '22'.repeat(32);
const ROOT = '44'.repeat(32);
const permissive = {
  invocation: 'modelSelectable' as const,
  toolAuthorization: false,
  subAgent: false,
  dynamicPreprocess: false,
};

let app: FastifyInstance;
let pool: Pool;

beforeAll(async () => {
  const dbModule = await import('../db/index.js');
  pool = dbModule.pool;
  const { applyMigrations } = await import('../db/migrator.js');
  await applyMigrations();
  const { buildApp } = await import('../app.js');
  app = await buildApp();
});

afterAll(async () => {
  await app?.close();
  await pool?.end();
});

beforeEach(async () => {
  await pool.query('truncate table users restart identity cascade');
});

describe('deployment sync', () => {
  it('D-01 plans one follow-latest update and a receipt advances every owner', async () => {
    const world = await setup('d01');
    const first = await addSkillRevision(world.token, world.assetId, null, 'v1');
    await markCompiled(world.userId, first.id, D1);
    const alpha = await bind(world, 'followLatest', null);
    const beta = await bind(world, 'followLatest', null);
    await subscribe(world, alpha.id);
    await subscribe(world, beta.id);
    const second = await addSkillRevision(world.token, world.assetId, first.id, 'v2');
    await markCompiled(world.userId, second.id, D2);
    await pool.query(
      `insert into owner_observations (
        user_id, device_id, target_group_id, owner_id, observed_revision_id, observed_digest, observed_generation,
        plan_id, attempt_id, receipt_id, applied_at, management_state, discovery_state, runtime_state
      ) values ($1,$2,'tg-skills',$3,$4,$5,'1',$6,$7,$8, now(), 'bound', 'expectedVisible', 'notVerified')`,
      [world.userId, world.deviceId, alpha.id, first.id, D1, randomUUID(), randomUUID(), randomUUID()],
    );

    const plan = await planFor(world);
    expect(plan.operations).toHaveLength(1);
    expect(plan.operations[0]?.outputDigest).toBe(D2);
    expect(plan.operations[0]?.expectedExistingState).toMatchObject({ kind: 'absent', digest: null });
    expect(plan.ownerSet.map((owner) => owner.ownerId).sort()).toEqual([alpha.id, beta.id].sort());
    expect(plan.ownerSet.every((owner) => owner.resolvedRevisionId === second.id)).toBe(true);

    const attempt = await beginDeployment(world.userId, plan.id, beginBody(plan), 'd01-begin');
    const again = await beginDeployment(world.userId, plan.id, beginBody(plan), 'd01-begin');
    expect(again.attemptId).toBe(attempt.attemptId);
    await recordDeploymentReceipt(world.userId, plan.id, receiptBody(plan, attempt.attemptId), 'd01-receipt');
    const observed = await pool.query<{ owner_id: string; observed_revision_id: string }>(
      'select owner_id, observed_revision_id from owner_observations where user_id = $1 order by owner_id',
      [world.userId],
    );
    expect(observed.rows).toHaveLength(2);
    expect(observed.rows.every((row) => row.observed_revision_id === second.id)).toBe(true);
  });

  it('D-02 rejects pinned v1 against follow v2 and does not store a plan', async () => {
    const world = await setup('d02');
    const first = await addSkillRevision(world.token, world.assetId, null, 'v1');
    await markCompiled(world.userId, first.id, D1);
    const pinned = await bind(world, 'pinned', first.id);
    const follower = await bind(world, 'followLatest', null);
    await subscribe(world, pinned.id);
    await subscribe(world, follower.id);
    const second = await addSkillRevision(world.token, world.assetId, first.id, 'v2');
    await markCompiled(world.userId, second.id, D2);

    const response = await send(world.token, 'POST', '/api/v1/deployment-plans', planPayload(world));
    expect(response.statusCode).toBe(409);
    expect(httpErrorBodySchema.parse(response.json()).error.code).toBe('TARGET_PATH_CONFLICT');
    const plans = await pool.query('select id from deployment_plans where user_id = $1', [world.userId]);
    expect(plans.rows).toHaveLength(0);
    const pinnedRow = await pool.query<{ resolved_revision_id: string }>('select resolved_revision_id from bindings where id = $1', [
      pinned.id,
    ]);
    expect(pinnedRow.rows[0]?.resolved_revision_id).toBe(first.id);
  });

  it('D-03 invalidates the old plan when follow-latest moves and does not replace an uncompiled package', async () => {
    const world = await setup('d03');
    const first = await addSkillRevision(world.token, world.assetId, null, 'v1');
    await markCompiled(world.userId, first.id, D1);
    const alpha = await bind(world, 'followLatest', null);
    await subscribe(world, alpha.id);
    const plan = await planFor(world);
    const second = await addSkillRevision(world.token, world.assetId, first.id, 'v2');
    await expect(beginDeployment(world.userId, plan.id, beginBody(plan), 'd03-begin')).rejects.toMatchObject({
      status: 409,
      code: 'STALE_PLAN',
    });
    const pending = await send(world.token, 'POST', '/api/v1/deployment-plans', planPayload(world));
    expect(pending.statusCode).toBe(409);
    expect(httpErrorBodySchema.parse(pending.json()).error.code).toBe('PENDING_COMPILATION');
    const plans = await pool.query('select id from deployment_plans where user_id = $1', [world.userId]);
    expect(plans.rows.map((row) => row.id)).toEqual([plan.id]);
    const observed = await pool.query('select owner_id from owner_observations where user_id = $1', [world.userId]);
    expect(observed.rows).toHaveLength(0);
    expect(second.id).not.toBe(first.id);
  });

  it('D-04 returns STALE_PLAN for subscription, mapping, profile, pin, and home changes with the same digest', async () => {
    const world = await setup('d04');
    const first = await addSkillRevision(world.token, world.assetId, null, 'v1');
    await markCompiled(world.userId, first.id, D1);
    const pinned = await bind(world, 'pinned', first.id);
    const follower = await bind(world, 'followLatest', null);
    await subscribe(world, pinned.id);
    await subscribe(world, follower.id);
    const alternate = await addSkillRevision(world.token, world.assetId, first.id, 'same-bytes');
    await markCompiled(world.userId, alternate.id, D1);

    const plan = await planFor(world);
    expect(plan.operations[0]?.outputDigest).toBe(D1);
    const home = { ...beginBody(plan), rootIdentityDigest: D2 };
    await expect(beginDeployment(world.userId, plan.id, home, 'd04-home')).rejects.toMatchObject({ code: 'STALE_PLAN' });

    const profile = await send(world.token, 'PUT', `/api/v1/devices/${world.deviceId}/agent-profiles/${world.profileId}`, {
      baseGeneration: '1',
      product: 'codex',
      surface: 'cli-home',
      version: '2.0.1',
      adapterVersion: '2026-11-22',
      support: 'native',
      evidence: [],
      runtimeVerified: false,
      capabilitiesDigest: null,
    });
    expect(profile.statusCode).toBe(200);
    await expect(beginDeployment(world.userId, plan.id, beginBody(plan), 'd04-profile')).rejects.toMatchObject({
      code: 'STALE_PLAN',
    });

    const mapped = await planFor(world);
    expect(mapped.operations[0]?.outputDigest).toBe(D1);
    const extra = await send(world.token, 'PUT', `/api/v1/device-projects/${randomUUID()}`, {
      deviceId: world.deviceId,
      projectId: world.projectId,
      localInstanceId: randomUUID(),
      baseGeneration: '0',
    });
    expect(extra.statusCode).toBe(200);
    await expect(beginDeployment(world.userId, mapped.id, beginBody(mapped), 'd04-map')).rejects.toMatchObject({
      code: 'STALE_PLAN',
    });

    const subscribed = await planFor(world);
    const moved = await send(world.token, 'PUT', `/api/v1/devices/${world.deviceId}/subscriptions/${follower.id}`, {
      baseGeneration: '1',
      localInstanceIds: [world.localInstanceId, randomUUID()],
      enabled: true,
      tombstone: false,
    });
    expect(moved.statusCode).toBe(200);
    await expect(beginDeployment(world.userId, subscribed.id, beginBody(subscribed), 'd04-sub')).rejects.toMatchObject({
      code: 'STALE_PLAN',
    });

    const pinnedPlan = await planFor(world);
    const patched = await send(world.token, 'PATCH', `/api/v1/bindings/${pinned.id}`, {
      baseGeneration: pinned.generation,
      revisionSelector: { kind: 'pinned', revisionId: alternate.id },
    });
    expect(patched.statusCode, JSON.stringify(patched.json())).toBe(200);
    await expect(beginDeployment(world.userId, pinnedPlan.id, beginBody(pinnedPlan), 'd04-pin')).rejects.toMatchObject({
      code: 'STALE_PLAN',
    });
    const after = await planFor(world);
    expect(after.operations[0]?.outputDigest).toBe(pinnedPlan.operations[0]?.outputDigest);
  });

  it('D-05 replays begin, drops an unstarted expired attempt, and keeps a late receipt behind the new desired', async () => {
    const world = await setup('d05');
    const first = await addSkillRevision(world.token, world.assetId, null, 'v1');
    await markCompiled(world.userId, first.id, D1);
    const alpha = await bind(world, 'followLatest', null);
    const beta = await bind(world, 'followLatest', null);
    await subscribe(world, alpha.id);
    await subscribe(world, beta.id);
    const plan = await planFor(world);
    const body = beginBody(plan);
    const attempt = await beginDeployment(world.userId, plan.id, body, 'd05-key');
    const replay = await beginDeployment(world.userId, plan.id, body, 'd05-key');
    expect(replay).toEqual(attempt);

    await pool.query(`update deployment_attempts set start_before = now() - interval '1 minute' where id = $1`, [
      attempt.attemptId,
    ]);
    await expect(beginDeployment(world.userId, plan.id, body, 'd05-key')).rejects.toMatchObject({ code: 'STALE_PLAN' });
    const attempts = await pool.query('select id from deployment_attempts where user_id = $1', [world.userId]);
    expect(attempts.rows).toHaveLength(1);

    await pool.query('update deployment_attempts set writing_started = true where id = $1', [attempt.attemptId]);
    const recovered = await beginDeployment(world.userId, plan.id, body, 'd05-key');
    expect(recovered.attemptId).toBe(attempt.attemptId);

    const second = await addSkillRevision(world.token, world.assetId, first.id, 'v2');
    await markCompiled(world.userId, second.id, D2);
    await recordDeploymentReceipt(world.userId, plan.id, receiptBody(plan, attempt.attemptId, '2026-11-23T12:00:00.000Z'), 'd05-late');
    const late = await pool.query<{ observed_revision_id: string }>('select observed_revision_id from owner_observations where user_id = $1', [
      world.userId,
    ]);
    expect(late.rows.every((row) => row.observed_revision_id === first.id)).toBe(true);
    const desired = await pool.query<{ resolved_revision_id: string }>('select resolved_revision_id from bindings where user_id = $1', [
      world.userId,
    ]);
    expect(desired.rows.every((row) => row.resolved_revision_id === second.id)).toBe(true);

    const next = await planFor(world);
    const nextAttempt = await beginDeployment(world.userId, next.id, beginBody(next), 'd05-next');
    await recordDeploymentReceipt(
      world.userId,
      next.id,
      receiptBody(next, nextAttempt.attemptId, '2026-11-23T12:05:00.000Z'),
      'd05-next-receipt',
    );
    await recordDeploymentReceipt(
      world.userId,
      plan.id,
      receiptBody(plan, attempt.attemptId, '2026-11-23T11:00:00.000Z', randomUUID()),
      'd05-older',
    );
    const finalObserved = await pool.query<{ observed_revision_id: string }>(
      'select observed_revision_id from owner_observations where user_id = $1',
      [world.userId],
    );
    expect(finalObserved.rows.every((row) => row.observed_revision_id === second.id)).toBe(true);
  });

  it('HTTP begin accepts a skill profile and still stores no attempt for a closed profile', async () => {
    const world = await setup('gate');
    const first = await addSkillRevision(world.token, world.assetId, null, 'v1');
    await markCompiled(world.userId, first.id, D1);
    const alpha = await bind(world, 'followLatest', null);
    await subscribe(world, alpha.id);
    const plan = await planFor(world);
    const stored = await pool.query<{ execution_profiles: { product: string; assetKind: string }[] }>(
      'select execution_profiles from deployment_plans where id = $1',
      [plan.id],
    );
    const skillProfiles = stored.rows[0]?.execution_profiles ?? [];
    expect(skillProfiles.every((profile) => profile.assetKind === 'skill')).toBe(true);
    expect(skillProfiles.map((profile) => profile.product).sort()).toEqual(['antigravity', 'codex', 'grok']);

    await pool.query('update deployment_plans set execution_profiles = $1::jsonb where id = $2', [
      JSON.stringify([{ product: 'claude', assetKind: 'command' }]),
      plan.id,
    ]);
    const closed = await send(world.token, 'POST', `/api/v1/deployment-plans/${plan.id}/begin`, beginBody(plan), {
      'idempotency-key': 'gate-begin-closed',
    });
    expect(closed.statusCode).toBe(409);
    expect(httpErrorBodySchema.parse(closed.json()).error.code).toBe('PRECONDITION_FAILED');
    const none = await pool.query('select id from deployment_attempts where user_id = $1', [world.userId]);
    expect(none.rows).toHaveLength(0);

    await pool.query('update deployment_plans set execution_profiles = $1::jsonb where id = $2', [
      JSON.stringify(skillProfiles),
      plan.id,
    ]);
    const opened = await send(world.token, 'POST', `/api/v1/deployment-plans/${plan.id}/begin`, beginBody(plan), {
      'idempotency-key': 'gate-begin-skill',
    });
    expect(opened.statusCode, JSON.stringify(opened.json())).toBe(200);
    const attempts = await pool.query('select id from deployment_attempts where user_id = $1', [world.userId]);
    expect(attempts.rows).toHaveLength(1);
  });

  it('returns CROSS_READER_SEMANTIC_GAP when skill bytes match but userOnly does not', async () => {
    const world = await setup('gap', 'userOnly');
    const first = await addSkillRevision(world.token, world.assetId, null, 'v1', 'userOnly');
    await markCompiled(world.userId, first.id, D1);
    const alpha = await bind(world, 'followLatest', null, 'userOnly');
    const beta = await bind(world, 'followLatest', null, 'userOnly');
    await subscribe(world, alpha.id);
    await subscribe(world, beta.id);
    const response = await send(world.token, 'POST', '/api/v1/deployment-plans', planPayload(world));
    expect(response.statusCode).toBe(409);
    expect(httpErrorBodySchema.parse(response.json()).error.code).toBe('CROSS_READER_SEMANTIC_GAP');
    const plans = await pool.query('select id from deployment_plans where user_id = $1', [world.userId]);
    expect(plans.rows).toHaveLength(0);
  });

  it('tombstones a direct scanner without deleting the subscription and rejects absolute paths', async () => {
    const world = await setup('tomb');
    const first = await addSkillRevision(world.token, world.assetId, null, 'v1');
    await markCompiled(world.userId, first.id, D1);
    const alpha = await bind(world, 'followLatest', null);
    const created = await subscribe(world, alpha.id);
    const removed = await send(world.token, 'PUT', `/api/v1/devices/${world.deviceId}/subscriptions/${alpha.id}`, {
      baseGeneration: created.generation,
      localInstanceIds: [world.localInstanceId],
      enabled: false,
      tombstone: true,
    });
    expect(removed.statusCode).toBe(200);
    const body = deviceSubscriptionSchema.parse(removed.json());
    expect(body.enabled).toBe(false);
    expect(body.tombstonedAt).not.toBeNull();
    const rows = await pool.query('select id, tombstoned_at from device_subscriptions where id = $1', [created.id]);
    expect(rows.rows).toHaveLength(1);
    expect(rows.rows[0]?.tombstoned_at).not.toBeNull();

    const absolute = await send(world.token, 'POST', '/api/v1/deployment-plans', {
      ...planPayload(world),
      logicalPath: { root: 'agentsProjectSkills', relativePath: '/Users/ximing/.agents/skills/ah-review' },
    });
    expect(absolute.statusCode).toBe(400);
    expect(httpErrorBodySchema.parse(absolute.json()).error.code).toBe('VALIDATION');
  });

  it('serves decimal sync cursors without revision bodies and resets an unknown since', async () => {
    const world = await setup('sync');
    const response = await send(world.token, 'GET', '/api/v1/sync?since=0');
    const page = syncPageSchema.parse(response.json());
    expect(page.resetRequired).toBe(false);
    expect(page.cursor).toMatch(/^(0|[1-9][0-9]*)$/);
    expect(JSON.stringify(page)).not.toContain('sync-secret-body');
    expect(page.changes.every((change) => change.resourceId !== null || change.revisionId === null)).toBe(true);
    expect(page.changes.some((change) => change.resource === 'project')).toBe(true);
    const ahead = syncPageSchema.parse((await send(world.token, 'GET', '/api/v1/sync?since=999')).json());
    expect(ahead.resetRequired).toBe(true);
    expect(ahead.changes).toEqual([]);
    expect(compareNumbers(ahead.cursor, '999')).toBeLessThan(0);
  });
});

interface World {
  token: string;
  userId: string;
  deviceId: string;
  projectId: string;
  localInstanceId: string;
  deviceProjectId: string;
  profileId: string;
  assetId: string;
  semantics: 'modelSelectable' | 'userOnly';
}

async function setup(name: string, semantics: 'modelSelectable' | 'userOnly' = 'modelSelectable'): Promise<World> {
  const { createAccount } = await import('../auth/auth.service.js');
  await createAccount({ displayName: name, password });
  const session = await login(name);
  const device = await send(session.token, 'POST', '/api/v1/devices', { name: `${name}-mac` });
  expect(device.statusCode).toBe(201);
  const deviceId = (device.json() as { id: string }).id;
  const pat = await send(session.token, 'POST', '/api/v1/auth/access-tokens', { deviceId, label: name });
  expect(pat.statusCode).toBe(201);
  const token = (pat.json() as { token: string }).token;
  const project = projectSchema.parse((await send(token, 'POST', '/api/v1/projects', { name: 'sync-secret-body', repositoryHint: null })).json());
  const localInstanceId = randomUUID();
  const deviceProjectId = randomUUID();
  const mapped = deviceProjectSchema.parse(
    (
      await send(token, 'PUT', `/api/v1/device-projects/${deviceProjectId}`, {
        deviceId,
        projectId: project.id,
        localInstanceId,
        baseGeneration: '0',
      })
    ).json(),
  );
  const profileId = randomUUID();
  const profile = await send(token, 'PUT', `/api/v1/devices/${deviceId}/agent-profiles/${profileId}`, {
    baseGeneration: '0',
    product: 'codex',
    surface: 'cli',
    version: '2.0.0',
    adapterVersion: '2026-11-22',
    support: 'native',
    evidence: [],
    runtimeVerified: false,
    capabilitiesDigest: null,
  });
  expect(profile.statusCode, JSON.stringify(profile.json())).toBe(200);
  const asset = await send(token, 'POST', '/api/v1/assets', { kind: 'skill', slug: 'ah-review', title: 'Review' });
  expect(asset.statusCode, JSON.stringify(asset.json())).toBe(201);
  return {
    token,
    userId: session.accountId,
    deviceId,
    projectId: project.id,
    localInstanceId,
    deviceProjectId: mapped.id,
    profileId,
    assetId: (asset.json() as { id: string }).id,
    semantics,
  };
}

async function bind(
  world: World,
  kind: 'pinned' | 'followLatest',
  revisionId: string | null,
  semantics: 'modelSelectable' | 'userOnly' = world.semantics,
) {
  const response = await send(world.token, 'POST', '/api/v1/bindings', {
    assetId: world.assetId,
    scope: 'project',
    projectId: world.projectId,
    targets: [{ product: 'codex', surface: 'project', nativeEntry: 'skill' }],
    revisionSelector: { kind, revisionId },
    enabled: true,
    generation: '0',
    requiredSemantics: { ...permissive, invocation: semantics },
  });
  expect(response.statusCode, JSON.stringify(response.json())).toBe(201);
  return bindingSchema.parse(response.json());
}

async function subscribe(world: World, bindingId: string) {
  const response = await send(world.token, 'PUT', `/api/v1/devices/${world.deviceId}/subscriptions/${bindingId}`, {
    baseGeneration: '0',
    localInstanceIds: [world.localInstanceId],
    enabled: true,
    tombstone: false,
  });
  expect(response.statusCode, JSON.stringify(response.json())).toBe(200);
  return deviceSubscriptionSchema.parse(response.json());
}

function planPayload(world: World) {
  return {
    deviceId: world.deviceId,
    localInstanceId: world.localInstanceId,
    targetGroupId: 'tg-skills',
    logicalPath: { root: 'agentsProjectSkills', relativePath: 'ah-review' },
    expectedExistingState: { kind: 'absent', digest: null, identity: null, mode: null, linkTarget: null },
    localMappingGeneration: '4',
    rootIdentityDigest: ROOT,
    discoveredReaders: [],
  };
}

async function planFor(world: World): Promise<DeploymentPlan> {
  const response = await send(world.token, 'POST', '/api/v1/deployment-plans', planPayload(world));
  expect(response.statusCode, JSON.stringify(response.json())).toBe(201);
  return deploymentPlanSchema.parse(response.json());
}

function beginBody(plan: DeploymentPlan): BeginDeploymentRequest {
  return beginDeploymentRequestSchema.parse({
    planDigest: plan.planDigest,
    ownerSetDigest: plan.ownerSetDigest,
    generations: plan.generations,
    localMappingGeneration: plan.localMappingGeneration,
    rootIdentityDigest: plan.rootIdentityDigest,
    ownershipBaseline: null,
    transactionPreimage: null,
  });
}

function receiptBody(plan: DeploymentPlan, attemptId: string, appliedAt = new Date().toISOString(), id = randomUUID()) {
  return deploymentReceiptSchema.parse({
    id,
    planId: plan.id,
    operationId: plan.operations[0]?.id,
    attemptId,
    phase: 'filesApplied',
    groupId: plan.targetGroupId,
    ownerSetDigest: plan.ownerSetDigest,
    outputDigest: plan.operations[0]?.outputDigest ?? null,
    fileHashes: [],
    managementState: 'bound',
    discoveryState: 'expectedVisible',
    discoverySource: 'shared-directory',
    runtimeState: 'pendingReload',
    error: null,
    appliedAt,
    ownershipBaseline: null,
    transactionPreimage: null,
  });
}

async function addSkillRevision(
  token: string,
  assetId: string,
  baseRevisionId: string | null,
  text: string,
  invocation: 'modelSelectable' | 'userOnly' = 'modelSelectable',
) {
  const response = await send(token, 'POST', `/api/v1/assets/${assetId}/revisions`, {
    baseRevisionId,
    content: {
      kind: 'skill',
      description: 'Review helper',
      requiredSemantics: { ...permissive, invocation },
      optionalExtensions: [],
      files: [
        {
          relativePath: 'SKILL.md',
          byteLength: text.length,
          digest: D1,
          mediaType: 'text/markdown',
          executable: false,
          text,
        },
      ],
    },
  });
  expect(response.statusCode, JSON.stringify(response.json())).toBe(201);
  return revisionSchema.parse(response.json());
}

async function markCompiled(userId: string, revisionId: string, digest: string): Promise<void> {
  const source = `accounts/${userId}/revisions/${revisionId}/source.bundle`;
  await pool.query('update revisions set source_object_key = $1 where id = $2 and user_id = $3', [source, revisionId, userId]);
  await pool.query(
    `insert into artifacts (user_id, revision_id, adapter_version, profile_key, digest, object_key)
     values ($1, $2, '2026-11-22', 'skill', $3, $4)`,
    [userId, revisionId, digest, `accounts/${userId}/revisions/${revisionId}/artifacts/${digest}.bundle`],
  );
}

async function login(displayName: string): Promise<{ token: string; accountId: string }> {
  const response = await app.inject({ method: 'POST', url: '/api/v1/auth/login', payload: { displayName, password } });
  expect(response.statusCode).toBe(200);
  const body = response.json() as { token: string; account: { id: string } };
  return { token: body.token, accountId: body.account.id };
}

async function send(
  token: string,
  method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE',
  url: string,
  payload?: unknown,
  extraHeaders?: Record<string, string>,
): Promise<{ statusCode: number; json: () => unknown }> {
  const response = await app.inject({
    method,
    url,
    headers: { authorization: `Bearer ${token}`, ...extraHeaders },
    ...(payload === undefined ? {} : { payload: payload as object }),
  });
  return { statusCode: response.statusCode, json: () => response.json() };
}

function compareNumbers(left: string, right: string): number {
  const a = BigInt(left);
  const b = BigInt(right);
  return a < b ? -1 : a > b ? 1 : 0;
}
