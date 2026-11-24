import {
  assetPageSchema,
  assetSchema,
  httpErrorBodySchema,
  meSchema,
  revisionSchema,
  sha256HexSchema,
} from '@agent-hub/dto';
import { spawn } from 'node:child_process';
import { createRequire } from 'node:module';
import path from 'node:path';
import { Writable } from 'node:stream';
import { fileURLToPath } from 'node:url';
import type { FastifyInstance } from 'fastify';
import type { Pool } from 'pg';
import { beforeAll, afterAll, beforeEach, describe, expect, it } from 'vitest';
import { loginResponseSchema } from '../http/schemas.js';
import { canonicalJson, sha256Hex } from '../revisions/canonical.js';

const serverRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');

const password = 'test-password-1';
const skillDigest = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

type Injected = { statusCode: number; body: string; json: () => unknown };

let app: FastifyInstance;
let pool: Pool;

beforeAll(async () => {
  const dbModule = await import('../db/index.js');
  pool = dbModule.pool;
  const { applyMigrations } = await import('../db/migrator.js');
  await applyMigrations();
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

describe('identity and assets', () => {
  it('serves liveness without claiming readiness is the same check', async () => {
    const live = await app.inject({ method: 'GET', url: '/health' });
    const ready = await app.inject({ method: 'GET', url: '/health/ready' });
    expect(live.statusCode).toBe(200);
    expect(live.json()).toEqual({ ok: true });
    expect(ready.statusCode).toBe(200);
    expect(ready.json()).toEqual({ ok: true });
  });

  it('registers an account, returns a session, and keeps init-account idempotent', async () => {
    const short = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/register',
      payload: { displayName: 'owner', password: 'short' },
    });
    expect(short.statusCode).toBe(400);
    expect(httpErrorBodySchema.parse(short.json()).error.code).toBe('VALIDATION');

    const created = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/register',
      payload: { displayName: 'owner', password },
    });
    expect(created.statusCode).toBe(201);
    const registered = loginResponseSchema.parse(created.json());
    expect(registered.account.displayName).toBe('owner');
    expect(registered.token.length).toBeGreaterThan(0);
    expect(created.body).not.toContain(password);

    const duplicate = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/register',
      payload: { displayName: 'owner', password },
    });
    expect(duplicate.statusCode).toBe(409);
    expect(httpErrorBodySchema.parse(duplicate.json()).error.code).toBe('CONFLICT');

    const first = await runInit('bootstrap', password);
    expect(first.code).toBe(0);
    expect(first.stdout).toMatch(/created account /);
    expect(first.stdout).not.toContain(password);
    expect(first.stderr).not.toContain(password);

    const again = await runInit('owner', 'different-password');
    expect(again.code).toBe(0);
    expect(again.stdout).toContain('account already exists');

    const login = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/login',
      payload: { displayName: 'owner', password },
    });
    expect(login.statusCode).toBe(200);
    const rejected = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/login',
      payload: { displayName: 'owner', password: 'different-password' },
    });
    expect(rejected.statusCode).toBe(401);
  });

  it('does not write plaintext session tokens into the users table across repeated logins', async () => {
    await seed('ada');
    const first = await login('ada');
    const second = await login('ada');
    expect(first.token).not.toBe(second.token);
    const users = await pool.query('select * from users');
    const blob = JSON.stringify(users.rows);
    expect(blob).not.toContain(first.token);
    expect(blob).not.toContain(second.token);
    expect(blob).not.toContain(password);
    expect(String(users.rows[0]?.password_hash)).toMatch(/^\$argon2id\$/);
    const sessions = await pool.query('select token_hash from sessions');
    expect(JSON.stringify(sessions.rows)).not.toContain(first.token);
    expect(sessions.rows.map((row) => row.token_hash)).toEqual(
      expect.arrayContaining([sha256Hex(first.token), sha256Hex(second.token)]),
    );
  });

  it('rejects unknown login fields and session use on asset routes', async () => {
    await seed('ada');
    const extra = await app.inject({
      method: 'POST',
      url: '/api/v1/auth/login',
      payload: { displayName: 'ada', password, role: 'admin' },
    });
    expect(extra.statusCode).toBe(400);
    const body = httpErrorBodySchema.parse(extra.json());
    expect(body.error.code).toBe('VALIDATION');
    expect(JSON.stringify(body.error.details)).toContain('role');

    const session = await login('ada');
    const assets = await authed('GET', '/api/v1/assets', session.token);
    expect(assets.statusCode).toBe(401);
    expect(httpErrorBodySchema.parse(assets.json()).error.code).toBe('UNAUTHENTICATED');
  });

  it('I-04 keeps two PATs independent and refuses a bare device id', async () => {
    await seed('ada');
    const session = await login('ada');
    const deviceA = await createDevice(session.token, 'Mac A');
    const deviceB = await createDevice(session.token, 'Mac B');
    const patA = await issuePat(session.token, deviceA.id, 'mac-a');
    const patB = await issuePat(session.token, deviceB.id, 'mac-b');
    expect(patA.token).not.toBe(patB.token);
    expect(patA.body.accessToken.preview).not.toBe(patA.token);

    const stored = await pool.query('select token_hash, preview, device_id from access_tokens');
    const storedBlob = JSON.stringify(stored.rows);
    expect(storedBlob).not.toContain(patA.token);
    expect(storedBlob).not.toContain(patB.token);
    expect(stored.rows.map((row) => row.token_hash)).toEqual(
      expect.arrayContaining([sha256Hex(patA.token), sha256Hex(patB.token)]),
    );

    const columns = await pool.query<{ column_name: string }>(
      `select column_name from information_schema.columns where table_schema = 'public' and table_name = 'access_tokens'`,
    );
    const names = columns.rows.map((row) => row.column_name);
    expect(names).toEqual(expect.arrayContaining(['token_hash', 'preview']));
    expect(names).not.toContain('token');
    expect(names).not.toContain('token_encrypted');

    const revoked = await authed('DELETE', `/api/v1/auth/access-tokens/${patA.body.accessToken.id}`, patB.token);
    expect(revoked.statusCode).toBe(200);
    expect(httpErrorBodySchema.safeParse(revoked.json()).success).toBe(false);
    expect(revoked.json()).toMatchObject({ id: patA.body.accessToken.id });

    const denied = await authed('GET', '/api/v1/me', patA.token);
    expect(denied.statusCode).toBe(401);
    const still = await authed('GET', '/api/v1/me', patB.token);
    expect(still.statusCode).toBe(200);
    expect(meSchema.parse(still.json()).devices).toHaveLength(2);

    for (const deviceId of [deviceA.id, deviceB.id]) {
      const bare = await authed('GET', '/api/v1/me', deviceId);
      expect(bare.statusCode).toBe(401);
      expect(httpErrorBodySchema.parse(bare.json()).error.code).toBe('UNAUTHENTICATED');
    }

    const minted = await authed('POST', '/api/v1/auth/access-tokens', patB.token, {
      deviceId: deviceB.id,
      label: 'should-fail',
    });
    expect(minted.statusCode).toBe(401);
  });

  it('S-15 rejects missing, revoked, and cross-account access without logging secrets', async () => {
    const lines: string[] = [];
    const stream = new Writable({
      write(chunk, _encoding, callback) {
        lines.push(chunk.toString());
        callback();
      },
    });
    const { buildApp, loggerOptions } = await import('../app.js');
    const logged = await buildApp({ logger: loggerOptions('info', stream) });
    try {
      await seed('ada');
      await seed('grace');
      const ada = await login('ada');
      const grace = await login('grace');
      const adaDevice = await createDevice(ada.token, 'Ada Mac');
      const adaPat = await issuePat(ada.token, adaDevice.id, 'ada');
      const gracePat = await issuePat(grace.token, null, 'grace-agent');
      const asset = await createPrompt(adaPat.token, 'ada-note', '艾达笔记', '只有艾达能看见');

      const anonymous = await logged.inject({ method: 'GET', url: '/api/v1/assets' });
      expect(anonymous.statusCode).toBe(401);
      expect(httpErrorBodySchema.parse(anonymous.json()).error.code).toBe('UNAUTHENTICATED');

      const hidden = await authed('GET', `/api/v1/assets/${asset.id}`, gracePat.token);
      expect(hidden.statusCode).toBe(404);
      expect(httpErrorBodySchema.parse(hidden.json()).error.code).toBe('NOT_FOUND');

      await authed('DELETE', `/api/v1/auth/access-tokens/${adaPat.body.accessToken.id}`, ada.token);
      const revoked = await logged.inject({
        method: 'GET',
        url: '/api/v1/assets',
        headers: { authorization: `Bearer ${adaPat.token}` },
      });
      expect(revoked.statusCode).toBe(401);

      const loggedText = lines.join('\n');
      expect(loggedText).not.toContain(password);
      expect(loggedText).not.toContain(ada.token);
      expect(loggedText).not.toContain(adaPat.token);
      expect(loggedText).not.toContain(gracePat.token);
    } finally {
      await logged.close();
    }
  });

  it('I-09 hides another user assets and does not sign an object URL', async () => {
    await seed('ada');
    await seed('grace');
    const adaPat = await patFor('ada', 'Ada Mac', 'ada');
    const gracePat = await patFor('grace', 'Grace Mac', 'grace');
    const asset = await createPrompt(adaPat.token, 'private-note', '私有标题', '私有正文麒麟');
    const revision = { id: asset.headRevisionId ?? '' };
    expect(revision.id).not.toBe('');

    const list = await authed('GET', `/api/v1/assets?${new URLSearchParams({ q: '麒麟' })}`, gracePat.token);
    expect(list.statusCode).toBe(200);
    expect(assetPageSchema.parse(list.json()).items).toEqual([]);

    for (const url of [
      `/api/v1/assets/${asset.id}`,
      `/api/v1/assets/${asset.id}/revisions`,
      `/api/v1/assets/${asset.id}/revisions/${revision.id}`,
    ]) {
      const response = await authed('GET', url, gracePat.token);
      expect(response.statusCode).toBe(404);
      expect(httpErrorBodySchema.parse(response.json()).error.code).toBe('NOT_FOUND');
    }

    const removed = await authed('DELETE', `/api/v1/assets/${asset.id}`, gracePat.token);
    expect(removed.statusCode).toBe(404);
    const still = await authed('GET', `/api/v1/assets/${asset.id}`, adaPat.token);
    expect(still.statusCode).toBe(200);

    const foreignDownload = await authed('POST', `/api/v1/revisions/${revision.id}/download`, gracePat.token);
    expect(foreignDownload.statusCode).toBe(404);
    const ownDownload = await authed('POST', `/api/v1/revisions/${revision.id}/download`, adaPat.token);
    expect(ownDownload.statusCode).toBe(501);
    const downloadBody = httpErrorBodySchema.parse(ownDownload.json());
    expect(downloadBody.error.code).toBe('UNSUPPORTED');
    expect(JSON.stringify(downloadBody)).not.toMatch(/https?:|s3:|presign/i);
  });

  it('creates, updates, lists, and deletes four asset kinds', async () => {
    await seed('ada');
    const pat = await patFor('ada', 'Ada Mac', 'ada');
    const command = await createAsset(pat.token, {
      kind: 'command',
      slug: 'ah-review',
      title: 'Review',
      description: '描述里的麒麟',
      tags: ['命令'],
      favorite: false,
    });
    const commandRevision = await addRevision(pat.token, command.id, null, commandContent('命令正文丙'));
    expect(commandRevision.sourceObjectKey).toBeNull();
    expect(commandRevision.manifest).toEqual([]);
    expect(commandRevision.contentDigest).toBe(sha256Hex(canonicalJson(commandRevision.content)));
    expect(sha256HexSchema.parse(commandRevision.contentDigest)).toBe(commandRevision.contentDigest);

    const skill = await createAsset(pat.token, { kind: 'skill', slug: 'ah-skill', title: 'Skill', tags: ['技能'] });
    const skillRevision = await addRevision(pat.token, skill.id, null, skillContent('技能正文甲'));
    expect(skillRevision.manifest).toHaveLength(2);
    expect(skillRevision.sourceObjectKey).toBeNull();

    const prompt = await createPrompt(pat.token, 'ah-prompt', '代码评审', '请审查这个变更');
    const rule = await createAsset(pat.token, { kind: 'rule', slug: 'ah-rule', title: 'Rule' });
    await addRevision(pat.token, rule.id, null, ruleContent('规则正文乙'));

    const favorite = await authed('PATCH', `/api/v1/assets/${prompt.id}`, pat.token, {
      favorite: true,
      tags: ['提示'],
      description: null,
    });
    expect(favorite.statusCode).toBe(200);
    expect(assetSchema.parse(favorite.json()).favorite).toBe(true);

    const byKind = await authed('GET', '/api/v1/assets?kind=command', pat.token);
    expect(assetPageSchema.parse(byKind.json()).items.map((item) => item.slug)).toEqual(['ah-review']);

    const byTag = await authed('GET', `/api/v1/assets?${new URLSearchParams({ tag: '提示', favorite: 'true' })}`, pat.token);
    expect(assetPageSchema.parse(byTag.json()).items.map((item) => item.id)).toEqual([prompt.id]);

    const byDescription = await authed('GET', `/api/v1/assets?${new URLSearchParams({ q: '麒麟' })}`, pat.token);
    expect(assetPageSchema.parse(byDescription.json()).items.map((item) => item.id)).toEqual([command.id]);

    const byBody = await authed('GET', `/api/v1/assets?${new URLSearchParams({ q: '审查' })}`, pat.token);
    expect(assetPageSchema.parse(byBody.json()).items.map((item) => item.id)).toEqual([prompt.id]);

    const bySkill = await authed('GET', `/api/v1/assets?${new URLSearchParams({ q: '技能正文' })}`, pat.token);
    expect(assetPageSchema.parse(bySkill.json()).items.map((item) => item.id)).toEqual([skill.id]);

    const byRule = await authed('GET', `/api/v1/assets?${new URLSearchParams({ q: '规则正文' })}`, pat.token);
    expect(assetPageSchema.parse(byRule.json()).items.map((item) => item.id)).toEqual([rule.id]);

    const literalPercent = await createAsset(pat.token, { kind: 'prompt', slug: 'percent', title: '100%完成' });
    const percentHit = await authed('GET', `/api/v1/assets?${new URLSearchParams({ q: '%完' })}`, pat.token);
    expect(assetPageSchema.parse(percentHit.json()).items.map((item) => item.id)).toEqual([literalPercent.id]);

    const unknown = await authed('POST', '/api/v1/assets', pat.token, {
      kind: 'prompt',
      slug: 'extra',
      title: 'Extra',
      ownerId: prompt.id,
    });
    expect(unknown.statusCode).toBe(400);
    expect(httpErrorBodySchema.parse(unknown.json()).error.code).toBe('VALIDATION');

    const duplicate = await authed('POST', '/api/v1/assets', pat.token, {
      kind: 'prompt',
      slug: 'ah-prompt',
      title: 'Again',
    });
    expect(duplicate.statusCode).toBe(409);
    expect(httpErrorBodySchema.parse(duplicate.json()).error.code).toBe('CONFLICT');

    const removed = await authed('DELETE', `/api/v1/assets/${rule.id}`, pat.token);
    expect(removed.statusCode).toBe(204);
    expect(removed.body).toBe('');
    const gone = await authed('GET', `/api/v1/assets/${rule.id}`, pat.token);
    expect(gone.statusCode).toBe(404);
  });

  it('pages assets with a decimal-string cursor', async () => {
    await seed('ada');
    const pat = await patFor('ada', 'Ada Mac', 'ada');
    const ids: string[] = [];
    for (const slug of ['page-a', 'page-b', 'page-c']) {
      const asset = await createAsset(pat.token, { kind: 'prompt', slug, title: slug });
      ids.push(asset.id);
    }
    const first = assetPageSchema.parse(
      (await authed('GET', '/api/v1/assets?limit=2&cursor=0', pat.token)).json(),
    );
    expect(first.items).toHaveLength(2);
    expect(first.nextCursor).toBe('2');
    const second = assetPageSchema.parse(
      (await authed('GET', '/api/v1/assets?limit=2&cursor=2', pat.token)).json(),
    );
    expect(second.items).toHaveLength(1);
    expect(second.nextCursor).toBeNull();
    expect(new Set([...first.items, ...second.items].map((item) => item.id))).toEqual(new Set(ids));

    const badCursor = await authed('GET', '/api/v1/assets?cursor=01', pat.token);
    expect(badCursor.statusCode).toBe(400);
    expect(httpErrorBodySchema.parse(badCursor.json()).error.code).toBe('VALIDATION');
  });

  it('S-01 returns 409 when two revisions share a base and does not overwrite the head', async () => {
    await seed('ada');
    const pat = await patFor('ada', 'Ada Mac', 'ada');
    const asset = await createPrompt(pat.token, 'shared', 'Shared', 'base');
    const [first, second] = await Promise.all([
      authed('POST', `/api/v1/assets/${asset.id}/revisions`, pat.token, {
        baseRevisionId: asset.headRevisionId,
        content: promptContent('winner-left'),
      }),
      authed('POST', `/api/v1/assets/${asset.id}/revisions`, pat.token, {
        baseRevisionId: asset.headRevisionId,
        content: promptContent('winner-right'),
      }),
    ]);
    const statuses = [first.statusCode, second.statusCode].sort((left, right) => left - right);
    expect(statuses).toEqual([201, 409]);
    const success = first.statusCode === 201 ? first : second;
    const conflict = first.statusCode === 409 ? first : second;
    const winner = revisionSchema.parse(success.json());
    const error = httpErrorBodySchema.parse(conflict.json());
    expect(error.error.code).toBe('CONFLICT');
    expect(error.error.details).toEqual({ headRevisionId: winner.id });

    const current = assetSchema.parse((await authed('GET', `/api/v1/assets/${asset.id}`, pat.token)).json());
    expect(current.headRevisionId).toBe(winner.id);
    expect(current.headRevisionId).not.toBe(asset.headRevisionId);
    const history = (
      await authed('GET', `/api/v1/assets/${asset.id}/revisions`, pat.token)
    ).json() as { items: Array<{ id: string; content: { body?: string } }> };
    expect(history.items).toHaveLength(2);
    const bodies = history.items.map((item) => item.content.body);
    expect(bodies.filter((body) => body === 'winner-left' || body === 'winner-right')).toHaveLength(1);

    const stale = await authed('POST', `/api/v1/assets/${asset.id}/revisions`, pat.token, {
      baseRevisionId: asset.headRevisionId,
      content: promptContent('too-late'),
    });
    expect(stale.statusCode).toBe(409);
    expect(httpErrorBodySchema.parse(stale.json()).error.code).toBe('CONFLICT');
    const after = assetSchema.parse((await authed('GET', `/api/v1/assets/${asset.id}`, pat.token)).json());
    expect(after.headRevisionId).toBe(winner.id);
  });
});

async function seed(displayName: string): Promise<void> {
  const { createAccount } = await import('../auth/auth.service.js');
  await createAccount({ displayName, password });
}

async function login(displayName: string): Promise<{ token: string; accountId: string }> {
  const response = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/login',
    payload: { displayName, password },
  });
  expect(response.statusCode).toBe(200);
  const body = response.json() as { token: string; account: { id: string } };
  return { token: body.token, accountId: body.account.id };
}

async function authed(method: 'GET' | 'POST' | 'PATCH' | 'DELETE', url: string, token: string, payload?: unknown): Promise<Injected> {
  const headers = { authorization: `Bearer ${token}` };
  const response =
    payload === undefined
      ? await app.inject({ method, url, headers })
      : await app.inject({ method, url, headers, payload: payload as object });
  return { statusCode: response.statusCode, body: response.body, json: () => response.json() };
}

async function createDevice(token: string, name: string): Promise<{ id: string }> {
  const response = await authed('POST', '/api/v1/devices', token, { name });
  expect(response.statusCode).toBe(201);
  return response.json() as { id: string };
}

async function issuePat(
  token: string,
  deviceId: string | null,
  label: string,
): Promise<{ token: string; body: { accessToken: { id: string; preview: string; deviceId: string | null } } }> {
  const response = await authed('POST', '/api/v1/auth/access-tokens', token, { deviceId, label });
  expect(response.statusCode).toBe(201);
  const body = response.json() as { token: string; accessToken: { id: string; preview: string; deviceId: string | null } };
  return { token: body.token, body: { accessToken: body.accessToken } };
}

async function patFor(displayName: string, deviceName: string, label: string): Promise<{ token: string }> {
  const session = await login(displayName);
  const device = await createDevice(session.token, deviceName);
  return issuePat(session.token, device.id, label);
}

async function createAsset(
  token: string,
  payload: { kind: string; slug: string; title: string; description?: string | null; tags?: string[]; favorite?: boolean },
): Promise<{ id: string; headRevisionId: string | null }> {
  const response = await authed('POST', '/api/v1/assets', token, payload);
  expect(response.statusCode, JSON.stringify(response.json())).toBe(201);
  return assetSchema.parse(response.json());
}

async function createPrompt(token: string, slug: string, title: string, body: string): Promise<{ id: string; headRevisionId: string | null }> {
  const asset = await createAsset(token, { kind: 'prompt', slug, title });
  const revision = await addRevision(token, asset.id, null, promptContent(body));
  return { id: asset.id, headRevisionId: revision.id };
}

async function addRevision(
  token: string,
  assetId: string,
  baseRevisionId: string | null,
  content: unknown,
): Promise<{ id: string; sourceObjectKey: string | null; manifest: unknown[]; contentDigest: string; content: { body?: string } }> {
  const response = await authed('POST', `/api/v1/assets/${assetId}/revisions`, token, { baseRevisionId, content });
  expect(response.statusCode, JSON.stringify(response.json())).toBe(201);
  return revisionSchema.parse(response.json()) as {
    id: string;
    sourceObjectKey: string | null;
    manifest: unknown[];
    contentDigest: string;
    content: { body?: string };
  };
}

function promptContent(body: string): unknown {
  return { kind: 'prompt', description: null, body, variables: [] };
}

function commandContent(body: string): unknown {
  return {
    kind: 'command',
    callName: 'ah-review',
    description: null,
    argumentHint: null,
    body,
    parameters: [],
    invocation: 'userOnly',
    disableModelInvocation: true,
    nativeEntry: { claudeCommand: true, grokCommand: false, codexPreset: false },
    codexPreset: null,
  };
}

function skillContent(text: string): unknown {
  return {
    kind: 'skill',
    description: 'Review helper',
    requiredSemantics: {
      invocation: 'userOnly',
      toolAuthorization: false,
      subAgent: false,
      dynamicPreprocess: false,
    },
    optionalExtensions: [],
    files: [
      {
        relativePath: 'SKILL.md',
        byteLength: 12,
        digest: skillDigest,
        mediaType: 'text/markdown',
        executable: false,
        text,
      },
      {
        relativePath: 'scripts/run.sh',
        byteLength: 24,
        digest: 'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
        mediaType: 'text/x-shellscript',
        executable: true,
        text: null,
      },
    ],
  };
}

function ruleContent(body: string): unknown {
  return {
    kind: 'rule',
    body,
    pathPatterns: ['src/**/*.ts'],
    matchBase: 'project',
    triggerEvents: ['read'],
    scope: 'user',
    targets: [{ product: 'claude', nativeEntry: 'paths' }],
    perTargetOptions: [],
  };
}

function runInit(displayName: string, initPassword: string): Promise<{ code: number; stdout: string; stderr: string }> {
  const require = createRequire(import.meta.url);
  const tsxCli = path.join(path.dirname(require.resolve('tsx/package.json')), 'dist/cli.mjs');
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [tsxCli, 'src/auth/init-account.ts'], {
      cwd: serverRoot,
      env: {
        ...process.env,
        NODE_ENV: 'test',
        INIT_ACCOUNT_DISPLAY_NAME: displayName,
        INIT_ACCOUNT_PASSWORD: initPassword,
      },
    });
    let stdout = '';
    let stderr = '';
    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', (chunk: string) => {
      stdout += chunk;
    });
    child.stderr.on('data', (chunk: string) => {
      stderr += chunk;
    });
    child.on('error', reject);
    child.on('close', (code) => {
      resolve({ code: code ?? 1, stdout, stderr });
    });
  });
}
