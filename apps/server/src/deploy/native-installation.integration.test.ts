import { createHash, randomUUID } from 'node:crypto';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import type { FastifyInstance } from 'fastify';
import { ADDITIONAL_SKILL_AGENTS, deploymentPlanSchema, beginDeploymentResponseSchema, type DeploymentPlan } from '@agent-hub/dto';
import { pool } from '../db/index.js';
import { applyMigrations } from '../db/migrator.js';
import { buildApp } from '../app.js';

let app: FastifyInstance;
const ownedUsers: string[] = [];
const digest = 'a'.repeat(64);
const semantics = { invocation: 'modelSelectable', toolAuthorization: false, subAgent: false, dynamicPreprocess: false };
beforeAll(async () => { await applyMigrations(); app = await buildApp({ logger: false }); });
afterAll(async () => {
  for (const id of ownedUsers) await pool.query('delete from users where id=$1', [id]);
  await app?.close(); await pool.end();
});

async function send(token: string | null, method: 'POST' | 'PUT' | 'GET', url: string, payload?: unknown) {
  return app.inject({ method, url, ...(payload === undefined ? {} : { payload: payload as object }),
    headers: { ...(token ? { authorization: `Bearer ${token}` } : {}), 'idempotency-key': randomUUID() } });
}
async function account() {
  const opened = await send(null, 'POST', '/api/v1/auth/register', { displayName: `native-install-${randomUUID()}`, password: randomUUID() });
  expect(opened.statusCode).toBe(201);
  const session = opened.json() as { token: string; account: { id: string } };
  ownedUsers.push(session.account.id);
  const device = await send(session.token, 'POST', '/api/v1/devices', { name: 'isolated readiness test' });
  expect(device.statusCode).toBe(201);
  const deviceId = (device.json() as { id: string }).id;
  const issued = await send(session.token, 'POST', '/api/v1/auth/access-tokens', { deviceId, label: 'native readiness' });
  expect(issued.statusCode).toBe(201);
  return { userId: session.account.id, deviceId, token: (issued.json() as { token: string }).token };
}
async function asset(token: string) {
  const created = await send(token, 'POST', '/api/v1/assets', { kind: 'skill', slug: `native-${randomUUID().slice(0, 8)}`, title: 'Native Skill readiness', description: null, tags: [], favorite: false, source: null });
  expect(created.statusCode).toBe(201);
  return created.json() as { id: string; slug: string };
}
async function revision(token: string, assetId: string, baseRevisionId: string | null) {
  const created = await send(token, 'POST', `/api/v1/assets/${assetId}/revisions`, { baseRevisionId, content: {
    kind: 'skill', description: 'Native readiness test', requiredSemantics: semantics, optionalExtensions: [],
    files: [{ relativePath: 'SKILL.md', byteLength: 1, digest, mediaType: 'text/markdown', executable: false, text: '# Native test' }],
  } });
  expect(created.statusCode).toBe(201);
  return created.json() as { id: string };
}
function begin(plan: DeploymentPlan) {
  return { planDigest: plan.planDigest, ownerSetDigest: plan.ownerSetDigest, generations: plan.generations,
    localMappingGeneration: plan.localMappingGeneration, rootIdentityDigest: plan.rootIdentityDigest, ownershipBaseline: null, transactionPreimage: null };
}

describe('native Skill installation server prerequisites (real test PG, no object-store access)', () => {
  it('advertises versioned native roots before mutations and requires PAT', async () => {
    const anonymous = await send(null, 'GET', '/api/v1/installation-readiness');
    expect(anonymous.statusCode).toBe(401);
    const world = await account();
    const response = await send(world.token, 'GET', '/api/v1/installation-readiness');
    expect(response.statusCode).toBe(200);
    expect(response.headers['cache-control']).toBe('no-store');
    expect(response.json()).toMatchObject({ protocolVersion: 1, exactRevisionCompile: true, nativeSkillEntry: 'native-skill-directory', adapterVersion: '2026-11-22' });
    const body = response.json() as { nativeSkillTargets: { logicalRoot: string; deploymentEnabled: boolean }[] };
    expect(body.nativeSkillTargets).toHaveLength(8 + ADDITIONAL_SKILL_AGENTS.length * 2);
    expect(body.nativeSkillTargets.every((target) => target.deploymentEnabled)).toBe(true);
    expect(body.nativeSkillTargets.some((target) => target.logicalRoot === 'claudeUserSkillLink')).toBe(false);
    expect(body.nativeSkillTargets.some((target) => target.logicalRoot === 'antigravityUserSkillsManifest')).toBe(false);
    expect(body.nativeSkillTargets.some((target) => target.logicalRoot === 'catpawUserSkills')).toBe(true);
    expect(body.nativeSkillTargets.some((target) => target.logicalRoot === 'catpawProjectSkills')).toBe(true);
  });
  it('compiles a precise older revision without replacing it with the current Head and isolates ownership', async () => {
    const world = await account(); const item = await asset(world.token);
    const older = await revision(world.token, item.id, null);
    const head = await revision(world.token, item.id, older.id);
    const response = await send(world.token, 'POST', `/api/v1/assets/${item.id}/revisions/${older.id}/compile`);
    expect(response.statusCode).toBe(202);
    expect(response.json()).toMatchObject({ type: 'compile_artifact', payload: { revisionId: older.id } });
    const after = await send(world.token, 'GET', `/api/v1/assets/${item.id}`);
    expect(after.json()).toMatchObject({ headRevisionId: head.id });
    const other = await account();
    const hidden = await send(other.token, 'POST', `/api/v1/assets/${item.id}/revisions/${older.id}/compile`);
    expect(hidden.statusCode).toBe(404);
    const differentAsset = await asset(world.token);
    const mismatched = await send(world.token, 'POST', `/api/v1/assets/${differentAsset.id}/revisions/${older.id}/compile`);
    expect(mismatched.statusCode).toBe(404);
  });

  it.each(['modelSelectable', 'userOnly'] as const)('checks %s invocation on an independent native Claude directory without weakening the gate', async (invocation) => {
    const world = await account(); const item = await asset(world.token);
    const requiredSemantics = { ...semantics, invocation };
    const text = `---\nname: ${item.slug}\ndescription: Native invocation regression\ndisable-model-invocation: ${invocation === 'userOnly'}\n---\n\nRead references progressively.\n`;
    const created = await send(world.token, 'POST', `/api/v1/assets/${item.id}/revisions`, { baseRevisionId: null, content: {
      kind: 'skill', description: 'Native invocation regression', requiredSemantics, optionalExtensions: [],
      files: [{ relativePath: 'SKILL.md', byteLength: Buffer.byteLength(text), digest: createHash('sha256').update(text).digest('hex'), mediaType: 'text/markdown', executable: false, text }],
    } });
    expect(created.statusCode).toBe(201);
    const rev = created.json() as { id: string };
    await pool.query('update revisions set source_object_key=$1 where id=$2', [`accounts/${world.userId}/revisions/${rev.id}/source.bundle`, rev.id]);
    await pool.query('insert into artifacts (user_id,revision_id,adapter_version,profile_key,digest,object_key) values ($1,$2,$3,$4,$5,$6)',
      [world.userId, rev.id, '2026-11-22', 'claude:skill', digest, `accounts/${world.userId}/revisions/${rev.id}/artifacts/${digest}.bundle`]);
    const binding = await send(world.token, 'POST', '/api/v1/bindings', { assetId: item.id, scope: 'user', projectId: null,
      targets: [{ product: 'claude', surface: 'user', nativeEntry: 'native-skill-directory' }], revisionSelector: { kind: 'pinned', revisionId: rev.id }, enabled: true, generation: '0', requiredSemantics: null });
    expect(binding.statusCode).toBe(201);
    const bindingId = (binding.json() as { id: string }).id;
    const subscribed = await send(world.token, 'PUT', `/api/v1/devices/${world.deviceId}/subscriptions/${bindingId}`, { baseGeneration: '0', localInstanceIds: [world.deviceId], enabled: true, tombstone: false });
    expect(subscribed.statusCode).toBe(200);
    const planned = await send(world.token, 'POST', '/api/v1/deployment-plans', { deviceId: world.deviceId, localInstanceId: world.deviceId,
      targetGroupId: `native-${randomUUID()}`, logicalPath: { root: 'claudeUserSkills', relativePath: item.slug }, expectedExistingState: { kind: 'absent', digest: null, identity: null, mode: null, linkTarget: null },
      localMappingGeneration: '1', rootIdentityDigest: 'b'.repeat(64), discoveredReaders: ['claude'] });
    if (invocation === 'userOnly') {
      expect(planned.statusCode).toBe(409);
      expect(planned.json()).toMatchObject({ error: { code: 'CROSS_READER_SEMANTIC_GAP', details: { replacesPackage: false, diagnostics: [{ reader: 'claude', semantic: 'invocation:userOnly', expression: 'unknown', evidenceKind: null, requiredSemantics }] } } });
      expect((await pool.query('select id from deployment_plans where user_id=$1', [world.userId])).rows).toHaveLength(0);
      expect((await pool.query('select id from deployment_attempts where user_id=$1', [world.userId])).rows).toHaveLength(0);
      return;
    }
    expect(planned.statusCode, planned.body).toBe(201);
    const plan = deploymentPlanSchema.parse(planned.json());
    expect(plan.ownerSet.map((member) => member.ownerId)).toEqual([bindingId]);
    expect(plan.operations[0]?.kind).toBe('replaceManagedDirectory');
    expect((await send(world.token, 'POST', `/api/v1/deployment-plans/${plan.id}/begin`, begin(plan))).statusCode).toBe(200);
  });

  it('keeps different pinned copies independent while preserving legacy shared owner conflicts', async () => {
    const world = await account(); const item = await asset(world.token);
    const first = await revision(world.token, item.id, null);
    const second = await revision(world.token, item.id, first.id);
    const third = await revision(world.token, item.id, second.id);
    for (const [rev, output] of [[first, 'a'.repeat(64)], [second, 'b'.repeat(64)], [third, 'c'.repeat(64)]] as const) {
      await pool.query('update revisions set source_object_key=$1 where id=$2', [`accounts/${world.userId}/revisions/${rev.id}/source.bundle`, rev.id]);
      await pool.query('insert into artifacts (user_id,revision_id,adapter_version,profile_key,digest,object_key) values ($1,$2,$3,$4,$5,$6)',
        [world.userId, rev.id, '2026-11-22', 'claude:skill', output, `accounts/${world.userId}/revisions/${rev.id}/artifacts/${output}.bundle`]);
    }
    const bind = async (product: string, revisionId: string, nativeEntry = 'native-skill-directory') => {
      const response = await send(world.token, 'POST', '/api/v1/bindings', { assetId: item.id, scope: 'user', projectId: null,
        targets: [{ product, surface: 'user', nativeEntry }], revisionSelector: { kind: 'pinned', revisionId }, enabled: true, generation: '0', requiredSemantics: null });
      expect(response.statusCode).toBe(201);
      const id = (response.json() as { id: string }).id;
      const subscribed = await send(world.token, 'PUT', `/api/v1/devices/${world.deviceId}/subscriptions/${id}`, { baseGeneration: '0', localInstanceIds: [world.deviceId], enabled: true, tombstone: false });
      expect(subscribed.statusCode).toBe(200); return id;
    };
    const claude = await bind('claude', first.id);
    const antigravity = await bind('antigravity', second.id);
    const grok = await bind('grok', third.id);
    const plan = async (root: string) => send(world.token, 'POST', '/api/v1/deployment-plans', { deviceId: world.deviceId, localInstanceId: world.deviceId,
      targetGroupId: `native-${randomUUID()}`, logicalPath: { root, relativePath: item.slug }, expectedExistingState: { kind: 'absent', digest: null, identity: null, mode: null, linkTarget: null },
      localMappingGeneration: '1', rootIdentityDigest: 'd'.repeat(64), discoveredReaders: [] });
    for (const [root, owner, output] of [['claudeUserSkills', claude, 'a'.repeat(64)], ['antigravityUserSkills', antigravity, 'b'.repeat(64)], ['agentsUserSkills', grok, 'c'.repeat(64)]]) {
      const response = await plan(root!);
      expect(response.statusCode).toBe(201);
      const actual = deploymentPlanSchema.parse(response.json());
      expect(actual.ownerSet.map((member) => member.ownerId)).toEqual([owner]);
      expect(actual.operations[0]?.outputDigest).toBe(output);
    }
    await bind('claude', first.id, 'legacy-shared-skill');
    const legacyShared = await plan('agentsUserSkills');
    expect(legacyShared.statusCode).toBe(409);
    expect(legacyShared.json()).toMatchObject({ error: { code: 'TARGET_PATH_CONFLICT' } });
    expect((await plan('claudeUserSkills')).statusCode).toBe(201);
  });

  it.each([
    ['claude', 'user', 'claudeUserSkills'], ['claude', 'project', 'claudeProjectSkills'],
    ['antigravity', 'user', 'antigravityUserSkills'], ['antigravity', 'project', 'agentsProjectSkills'],
    ['codex', 'user', 'agentsUserSkills'], ['grok', 'project', 'agentsProjectSkills'],
    ['catpaw', 'user', 'catpawUserSkills'], ['opencode', 'project', 'opencodeProjectSkills'],
    ['cline', 'project', 'agentsProjectSkills'], ['pi', 'user', 'piUserSkills'],
  ] as const)('plans and begins a native directory for %s/%s without pretending local runtime verification', async (product, scope, root) => {
    const world = await account(); const item = await asset(world.token); const rev = await revision(world.token, item.id, null);
    await pool.query('update revisions set source_object_key=$1 where id=$2', [`accounts/${world.userId}/revisions/${rev.id}/source.bundle`, rev.id]);
    await pool.query('insert into artifacts (user_id,revision_id,adapter_version,profile_key,digest,object_key) values ($1,$2,$3,$4,$5,$6)',
      [world.userId, rev.id, '2026-11-22', `${product}:skill`, digest, `accounts/${world.userId}/revisions/${rev.id}/artifacts/${digest}.bundle`]);
    let projectId: string | null = null;
    const instanceId = scope === 'user' ? world.deviceId : randomUUID().toUpperCase();
    if (scope === 'project') {
      const project = await send(world.token, 'POST', '/api/v1/projects', { name: 'isolated native project', repositoryHint: null });
      projectId = (project.json() as { id: string }).id;
      const mapping = await send(world.token, 'PUT', `/api/v1/device-projects/${randomUUID()}`, { deviceId: world.deviceId, projectId, localInstanceId: instanceId, baseGeneration: '0' });
      expect(mapping.statusCode).toBe(200);
    }
    const profile = await send(world.token, 'PUT', `/api/v1/devices/${world.deviceId}/agent-profiles/${randomUUID()}`, {
      baseGeneration: '0', product, surface: 'cli', version: 'unknown', adapterVersion: '2026-11-22', support: 'native', evidence: [], runtimeVerified: false, capabilitiesDigest: null,
    });
    expect(profile.statusCode).toBe(200);
    expect(profile.json()).toMatchObject({ runtimeVerified: false, version: "unknown" });
    const binding = await send(world.token, 'POST', '/api/v1/bindings', { assetId: item.id, scope, projectId,
      targets: [{ product, surface: scope, nativeEntry: "native-skill-directory" }], revisionSelector: { kind: 'pinned', revisionId: rev.id }, enabled: true, generation: '0', requiredSemantics: null });
    expect(binding.statusCode).toBe(201);
    const bindingId = (binding.json() as { id: string }).id;
    const subscription = await send(world.token, 'PUT', `/api/v1/devices/${world.deviceId}/subscriptions/${bindingId}`, { baseGeneration: '0', localInstanceIds: [instanceId], enabled: true, tombstone: false });
    expect(subscription.statusCode).toBe(200);
    // PostgreSQL canonicalizes uuid[] values as well as uuid mapping columns.
    expect(subscription.json()).toMatchObject({ localInstanceIds: [instanceId.toLowerCase()] });
    const planned = await send(world.token, 'POST', '/api/v1/deployment-plans', { deviceId: world.deviceId, localInstanceId: instanceId,
      targetGroupId: `native-${randomUUID()}`, logicalPath: { root, relativePath: item.slug }, expectedExistingState: { kind: 'absent', digest: null, identity: null, mode: null, linkTarget: null },
      localMappingGeneration: '1', rootIdentityDigest: 'b'.repeat(64), discoveredReaders: [] });
    expect(planned.statusCode, planned.body).toBe(201);
    const plan = deploymentPlanSchema.parse(planned.json());
    expect(plan.localInstanceId).toBe(instanceId.toLowerCase());
    expect(plan.operations).toHaveLength(1);
    expect(plan.operations[0]).toMatchObject({ kind: 'replaceManagedDirectory', logicalPath: { root, relativePath: item.slug }, outputDigest: digest });
    const admission = await send(world.token, 'POST', `/api/v1/deployment-plans/${plan.id}/begin`, begin(plan));
    expect(admission.statusCode).toBe(200);
    expect(beginDeploymentResponseSchema.parse(admission.json()).planId).toBe(plan.id);
  });
});
