import { randomUUID } from 'node:crypto';
import { assetPageSchema, assetSchema, httpErrorBodySchema, syncPageSchema, type Asset } from '@agent-hub/dto';
import type { FastifyInstance } from 'fastify';
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from 'vitest';
import { db, pool } from '../db/index.js';
import { applyMigrations } from '../db/migrator.js';
import { buildApp } from '../app.js';
import { commitRevision } from '../revisions/revision.service.js';
import { compileClaimedArtifact, enqueueCompile } from '../jobs/compile-artifact.js';
import { jobs } from '../db/schema.js';
import * as storage from '../storage/client.js';

// Keep real PostgreSQL and API behavior; any object-store operation is a test failure.
vi.mock('../storage/client.js', () => {
  const forbidden = () => vi.fn(() => { throw new Error('Unexpected object-store access'); });
  return { presignPut: forbidden(), presignGet: forbidden(), readObject: forbidden(), putVerifiedObject: forbidden(), deleteObject: forbidden(), listObjectKeys: forbidden() };
});

let app: FastifyInstance;
const ownedUsers: string[] = [];
const reference = {
  pluginId: 'example-skills', externalId: '1001', externalName: 'example-skill',
  upstreamVersion: '1.0.0', expectedDigest: 'a'.repeat(64), locatorHints: { spaceId: '12' },
};
const semantics = { invocation: 'modelSelectable' as const, toolAuthorization: false, subAgent: false, dynamicPreprocess: false };
const content = { kind: 'skill' as const, description: 'Local preview only', requiredSemantics: semantics, optionalExtensions: [], files: [] };

beforeAll(async () => {
  await applyMigrations();
  app = await buildApp({ logger: false });
});
afterEach(() => {
  for (const method of Object.values(storage)) expect(method).not.toHaveBeenCalled();
  vi.clearAllMocks();
});
afterAll(async () => {
  for (const id of ownedUsers) await pool.query('delete from users where id=$1', [id]);
  await app?.close();
  await pool.end();
});

async function send(token: string | null, method: 'POST' | 'GET' | 'PATCH' | 'DELETE', url: string, payload?: unknown) {
  return app.inject({ method, url, ...(payload === undefined ? {} : { payload: payload as object }),
    headers: token ? { authorization: `Bearer ${token}` } : {} });
}
async function account() {
  const opened = await send(null, 'POST', '/api/v1/auth/register', { displayName: `reference-${randomUUID()}`, password: randomUUID() });
  expect(opened.statusCode).toBe(201);
  const session = opened.json() as { token: string; account: { id: string } };
  ownedUsers.push(session.account.id);
  const device = await send(session.token, 'POST', '/api/v1/devices', { name: 'Reference test Mac' });
  expect(device.statusCode).toBe(201);
  const deviceId = (device.json() as { id: string }).id;
  const issued = await send(session.token, 'POST', '/api/v1/auth/access-tokens', { deviceId, label: 'Reference tests' });
  expect(issued.statusCode).toBe(201);
  return { userId: session.account.id, deviceId, token: (issued.json() as { token: string }).token };
}
async function create(token: string, extra: Record<string, unknown> = {}): Promise<Asset> {
  const response = await send(token, 'POST', '/api/v1/assets', {
    kind: 'skill', slug: `example-${randomUUID()}`, title: 'Example Skill', tags: ['tools'],
    storageMode: 'externalReference', externalReference: reference, ...extra,
  });
  expect(response.statusCode, response.body).toBe(201);
  return assetSchema.parse(response.json());
}
function binding(assetId: string) {
  return { assetId, scope: 'user', projectId: null,
    targets: [{ product: 'codex', surface: 'user', nativeEntry: 'native-skill-directory' }],
    revisionSelector: { kind: 'followLatest', revisionId: null }, enabled: true, generation: '0', requiredSemantics: semantics };
}
async function expectNoContentRows(userId: string) {
  for (const table of ['revisions', 'upload_sessions', 'jobs', 'artifacts', 'deployment_plans']) {
    const rows = await pool.query<{ count: string }>(`select count(*) from ${table} where user_id=$1`, [userId]);
    expect(rows.rows[0]?.count, table).toBe('0');
  }
}

describe('external reference metadata and hard guards (real test PostgreSQL)', () => {
  it('creates, updates, lists, syncs and deletes metadata, storing description only on explicit input', async () => {
    const world = await account();
    const created = await create(world.token);
    expect(created).toMatchObject({ storageMode: 'externalReference', externalReference: reference, description: null, headRevisionId: null });
    const initialSync = await send(world.token, 'GET', '/api/v1/sync?since=0');
    expect(initialSync.statusCode).toBe(200);
    const first = syncPageSchema.parse(initialSync.json());
    expect(first.changes).toEqual(expect.arrayContaining([expect.objectContaining({ resource: 'asset', resourceId: created.id, revisionId: null, op: 'upsert' })]));
    const patched = await send(world.token, 'PATCH', `/api/v1/assets/${created.id}`, {
      externalReference: { upstreamVersion: '2.0.0', expectedDigest: null, externalName: 'renamed-skill', locatorHints: { spaceId: '34' } },
    });
    expect(patched.statusCode, patched.body).toBe(200);
    expect(assetSchema.parse(patched.json())).toMatchObject({ description: null, externalReference: { ...reference, upstreamVersion: '2.0.0', expectedDigest: null, externalName: 'renamed-skill', locatorHints: { spaceId: '34' } } });
    const updatedSync = await send(world.token, 'GET', `/api/v1/sync?since=${first.cursor}`);
    expect(syncPageSchema.parse(updatedSync.json()).changes).toEqual([expect.objectContaining({ resource: 'asset', resourceId: created.id, op: 'upsert' })]);
    const note = await send(world.token, 'PATCH', `/api/v1/assets/${created.id}`, { description: 'My non-sensitive note' });
    expect(note.statusCode).toBe(200);
    expect(assetSchema.parse(note.json()).description).toBe('My non-sensitive note');
    const withNote = await create(world.token, { description: 'Explicit creation note' });
    expect(withNote.description).toBe('Explicit creation note');
    const hosted = await create(world.token, { storageMode: 'hosted', externalReference: null });
    expect(hosted.storageMode).toBe('hosted');
    for (const mode of ['hosted', 'externalReference']) {
      const listed = await send(world.token, 'GET', `/api/v1/assets?storageMode=${mode}`);
      expect(listed.statusCode).toBe(200);
      const items = assetPageSchema.parse(listed.json()).items;
      expect(items.length).toBe(mode === 'hosted' ? 1 : 2);
      expect(items.every(item => item.storageMode === mode)).toBe(true);
    }
    const stored = await pool.query('select description from assets where id=$1', [created.id]);
    expect(stored.rows[0]?.description).toBe('My non-sensitive note');
    const deleted = await send(world.token, 'DELETE', `/api/v1/assets/${created.id}`);
    expect(deleted.statusCode).toBe(204);
    const deletedSync = await send(world.token, 'GET', '/api/v1/sync?since=0');
    expect(syncPageSchema.parse(deletedSync.json()).changes).toEqual(expect.arrayContaining([expect.objectContaining({ resourceId: created.id, op: 'delete' })]));
    await expectNoContentRows(world.userId);
  });

  it('rejects revisions, direct commits, uploads, bindings and both compile routes without any content side effects', async () => {
    const world = await account();
    const asset = await create(world.token);
    const requests: ['POST', string, unknown, string][] = [
      ['POST', `/api/v1/assets/${asset.id}/revisions`, { baseRevisionId: null, content }, 'EXTERNAL_REFERENCE_NO_CONTENT'],
      ['POST', '/api/v1/uploads', { assetId: asset.id, baseRevisionId: null, contentDigest: 'a'.repeat(64), byteLength: 10, fileCount: 1, content }, 'EXTERNAL_REFERENCE_NO_CONTENT'],
      ['POST', '/api/v1/bindings', binding(asset.id), 'EXTERNAL_REFERENCE_LOCAL_INSTALL_ONLY'],
      ['POST', `/api/v1/assets/${asset.id}/compile`, undefined, 'EXTERNAL_REFERENCE_LOCAL_INSTALL_ONLY'],
      ['POST', `/api/v1/assets/${asset.id}/revisions/${randomUUID()}/compile`, undefined, 'EXTERNAL_REFERENCE_LOCAL_INSTALL_ONLY'],
    ];
    for (const [method, url, payload, code] of requests) {
      const response = await send(world.token, method, url, payload);
      expect(response.statusCode, response.body).toBe(400);
      expect(httpErrorBodySchema.parse(response.json()).error.code).toBe(code);
    }
    await expect(db.transaction(tx => commitRevision(tx, world.userId, asset.id, { baseRevisionId: null, content, sourceObjectKey: null })))
      .rejects.toMatchObject({ status: 400, code: 'EXTERNAL_REFERENCE_NO_CONTENT' });
    expect((await pool.query('select count(*) from bindings where user_id=$1', [world.userId])).rows[0]?.count).toBe('0');
    await expectNoContentRows(world.userId);
  });

  it('refuses identity changes, invalid metadata and cross-account access', async () => {
    const world = await account();
    const asset = await create(world.token);
    for (const payload of [
      { storageMode: 'hosted' }, { externalReference: { pluginId: 'other-skills' } },
      { externalReference: { externalId: '2002' } }, { externalReference: null },
      { externalReference: { description: 'Upstream description' } },
    ]) expect((await send(world.token, 'PATCH', `/api/v1/assets/${asset.id}`, payload)).statusCode).toBe(400);
    const hosted = await create(world.token, { storageMode: 'hosted', externalReference: null });
    expect((await send(world.token, 'PATCH', `/api/v1/assets/${hosted.id}`, { externalReference: { upstreamVersion: '2' } })).statusCode).toBe(400);
    const other = await account();
    for (const [method, path, payload] of [
      ['GET', `/api/v1/assets/${asset.id}`, undefined],
      ['PATCH', `/api/v1/assets/${asset.id}`, { externalReference: { upstreamVersion: '3' } }],
      ['POST', `/api/v1/assets/${asset.id}/revisions`, { baseRevisionId: null, content }],
      ['POST', '/api/v1/bindings', binding(asset.id)],
    ] as const) expect((await send(other.token, method, path, payload)).statusCode).toBe(404);
    expect(assetSchema.parse((await send(world.token, 'GET', `/api/v1/assets/${asset.id}`)).json()).externalReference).toEqual(reference);
    await expectNoContentRows(world.userId);
  });

  it('enforces database invariants and defaults existing hosted rows', async () => {
    const world = await account();
    const asset = await create(world.token);
    for (const [column, value] of [['storage_mode', 'unsupported'], ['kind', 'prompt'], ['head_revision_id', randomUUID()]] as const) {
      await expect(pool.query(`update assets set ${column}=$1 where id=$2`, [value, asset.id])).rejects.toMatchObject({ code: '23514' });
    }
    await expect(pool.query('update assets set external_reference=null where id=$1', [asset.id])).rejects.toMatchObject({ code: '23514' });
    const hosted = await pool.query("insert into assets (user_id,kind,slug,title) values ($1,'skill',$2,'Hosted') returning storage_mode,external_reference", [world.userId, `hosted-${randomUUID()}`]);
    expect(hosted.rows[0]).toEqual({ storage_mode: 'hosted', external_reference: null });
    await expect(pool.query("update assets set storage_mode='hosted' where id=$1", [asset.id])).rejects.toMatchObject({ code: '23514' });
  });

  it('blocks plans and compilation even for preexisting legacy binding/revision rows', async () => {
    const world = await account();
    const asset = await create(world.token);
    const localInstanceId = randomUUID();
    const inserted = await pool.query(`insert into bindings (user_id,asset_id,scope,targets,revision_selector,enabled,generation,required_semantics)
      values ($1,$2,'user',$3,$4,true,'1',$5) returning id`, [world.userId, asset.id, JSON.stringify(binding(asset.id).targets), JSON.stringify(binding(asset.id).revisionSelector), JSON.stringify(semantics)]);
    const bindingId = inserted.rows[0]?.id as string;
    await pool.query(`insert into device_subscriptions (user_id,device_id,binding_id,local_instance_ids,enabled,generation)
      values ($1,$2,$3,$4,true,'1')`, [world.userId, world.deviceId, bindingId, [localInstanceId]]);
    const plan = await send(world.token, 'POST', '/api/v1/deployment-plans', {
      deviceId: world.deviceId, localInstanceId, targetGroupId: 'external-skill',
      logicalPath: { root: 'agentsUserSkills', relativePath: asset.slug },
      expectedExistingState: { kind: 'absent', digest: null, identity: null, mode: null, linkTarget: null },
      localMappingGeneration: '1', rootIdentityDigest: 'b'.repeat(64), discoveredReaders: [],
    });
    expect(plan.statusCode, plan.body).toBe(400);
    expect(httpErrorBodySchema.parse(plan.json()).error.code).toBe('EXTERNAL_REFERENCE_LOCAL_INSTALL_ONLY');
    await expectNoContentRows(world.userId);

    // A legacy/direct row cannot cause either compilation entry point to touch S3.
    const insertedRevision = await pool.query(`insert into revisions (user_id,asset_id,kind,content_digest,manifest,content)
      values ($1,$2,'skill',$3,'[]',$4) returning id`, [world.userId, asset.id, 'c'.repeat(64), JSON.stringify(content)]);
    const revisionId = insertedRevision.rows[0]?.id as string;
    await expect(enqueueCompile(world.userId, revisionId)).rejects.toMatchObject({ status: 400, code: 'EXTERNAL_REFERENCE_LOCAL_INSTALL_ONLY' });
    const [job] = await db.insert(jobs).values({ userId: world.userId, type: 'compile_artifact', status: 'running', payload: { revisionId }, leaseId: randomUUID() }).returning();
    if (!job) throw new Error('Could not seed legacy job');
    await compileClaimedArtifact(job);
    const failed = await pool.query('select status,last_error from jobs where id=$1', [job.id]);
    expect(failed.rows[0]).toMatchObject({ status: 'failed', last_error: 'External references can only be installed locally.' });
    expect((await pool.query('select count(*) from artifacts where user_id=$1', [world.userId])).rows[0]?.count).toBe('0');
    expect((await pool.query('select source_object_key from revisions where id=$1', [revisionId])).rows[0]?.source_object_key).toBeNull();
  });
});
