import { assetSchema, jobSchema, revisionSchema, uploadSessionSchema } from '@agent-hub/dto';
import { eq } from 'drizzle-orm';
import { spawn } from 'node:child_process';
import { createRequire } from 'node:module';
import { randomUUID } from 'node:crypto';
import path from 'node:path';
import { Writable } from 'node:stream';
import { fileURLToPath } from 'node:url';
import type { FastifyInstance } from 'fastify';
import type { Pool } from 'pg';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { config } from '../config.js';
import { db } from '../db/index.js';
import { jobs } from '../db/schema.js';
import { claimDueJobs, markSucceededIfLease, processDueJobs, recoverStuckJobs } from '../jobs/queue.js';
import { commitPublishedUpload } from '../jobs/verify-upload.js';
import { revisionDownloadResponseSchema } from '../http/schemas.js';
import { deleteObject, listObjectKeys } from '../storage/client.js';
import { encodeUstar, sha256Bytes } from '../uploads/bundle.js';
import { finalizeOpenUpload } from '../uploads/upload.service.js';

if (config.NODE_ENV !== 'test' || config.ATTACHMENT_S3_BUCKET !== 'agent-hub-test' || config.ATTACHMENT_S3_ENDPOINT.length === 0) {
  throw new Error('Upload integration requires .env.test with bucket agent-hub-test');
}

const serverRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const password = 'test-password-1';
const endpointHost = new URL(config.ATTACHMENT_S3_ENDPOINT).host;

type Injected = { statusCode: number; body: string; json: () => unknown };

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

describe('upload publish', () => {
  it('starts the worker as its own process and does not treat a quiet queue as success publishing', async () => {
    const result = await runWorkerOnce();
    expect(result.code).toBe(0);
    expect(result.stdout).toContain('"event":"worker.ready"');
    expect(`${result.stdout}\n${result.stderr}`).not.toMatch(/X-Amz-Signature|https?:\/\//i);
  });

  it('rolls back the validating state when enqueue cannot commit', async () => {
    const { token, userId } = await patFor('ada');
    const asset = await createPromptAsset(token);
    const bytes = bundleBytes('rollback');
    const created = await openUpload(token, asset.id, bytes);
    try {
      await expect(
        db.transaction(async (tx) => {
          await finalizeOpenUpload(tx, userId, created.upload.id, null);
          throw new Error('rollback');
        }),
      ).rejects.toThrow('rollback');
      const stored = await pool.query<{ state: string }>('select state from upload_sessions where id = $1', [
        created.upload.id,
      ]);
      expect(stored.rows[0]?.state).toBe('open');
      const queued = await pool.query<{ n: number }>('select count(*)::int as n from jobs');
      expect(Number(queued.rows[0]?.n)).toBe(0);
    } finally {
      await sweep(userId);
    }
  });

  it('gives two workers different jobs with SKIP LOCKED', async () => {
    const { token, userId } = await patFor('ada');
    const asset = await createPromptAsset(token);
    const first = await openUpload(token, asset.id, bundleBytes('one'));
    const second = await openUpload(token, asset.id, bundleBytes('two'));
    const clientA = await pool.connect();
    const clientB = await pool.connect();
    try {
      await finalize(token, first.upload.id);
      await finalize(token, second.upload.id);
      await clientA.query('begin');
      await clientB.query('begin');
      const sql = `select id from jobs where status = 'pending' and type = 'verify_upload' order by run_at, id for update skip locked limit 1`;
      const lockedA = await clientA.query<{ id: string }>(sql);
      const lockedB = await clientB.query<{ id: string }>(sql);
      expect(lockedA.rows[0]?.id).toBeTruthy();
      expect(lockedB.rows[0]?.id).toBeTruthy();
      expect(lockedA.rows[0]?.id).not.toBe(lockedB.rows[0]?.id);
    } finally {
      await clientA.query('rollback').catch(() => undefined);
      await clientB.query('rollback').catch(() => undefined);
      clientA.release();
      clientB.release();
      await sweep(userId);
    }
  });

  it('does not let an old lease publish, then publishes one object after reclaim', async () => {
    const { token, userId } = await patFor('ada');
    const asset = await createPromptAsset(token);
    const bytes = bundleBytes('lease');
    const created = await openUpload(token, asset.id, bytes);
    try {
      await putStaging(created.put.url, bytes);
      const pending = await finalize(token, created.upload.id);
      const [claimed] = await claimDueJobs();
      expect(claimed?.id).toBe(pending.id);
      expect(claimed?.leaseId).toBeTruthy();
      const stolen = randomUUID();
      await db.update(jobs).set({ leaseId: stolen }).where(eq(jobs.id, pending.id));
      const late = await commitPublishedUpload(claimed!, publishedKeyGuess());
      expect(late).toBe('lost-lease');
      expect(await markSucceededIfLease(pending.id, claimed!.leaseId!)).toBe(false);
      await db.update(jobs).set({ updatedAt: new Date(Date.now() - 120_000) }).where(eq(jobs.id, pending.id));
      expect(await recoverStuckJobs()).toBe(1);
      expect(await processDueJobs()).toBe(1);
      const keys = await officialKeys(userId);
      expect(keys).toHaveLength(1);
      const downloaded = await downloadBytes(token, await headRevisionId(token, asset.id));
      expect(downloaded).toEqual(bytes);
    } finally {
      await sweep(userId);
    }
  }, 90_000);

  it('publishes the verified bytes once and keeps them after staging is overwritten', async () => {
    const lines: string[] = [];
    const stream = new Writable({
      write(chunk, _encoding, callback) {
        lines.push(String(chunk));
        callback();
      },
    });
    const { buildApp, loggerOptions } = await import('../app.js');
    const logged = await buildApp({ logger: loggerOptions('info', stream) });
    const { token, userId } = await patFor('ada');
    const other = await patFor('grace');
    const asset = await createPromptAsset(token);
    const bytes = bundleBytes('published');
    const created = await openUpload(token, asset.id, bytes);
    try {
      const putUrl = new URL(created.put.url);
      expect(putUrl.host).toBe(endpointHost);
      expect(putUrl.pathname.includes(`/staging/${userId}/${created.upload.id}/source.bundle`)).toBe(true);
      expect(putUrl.pathname.includes('/accounts/')).toBe(false);
      await putStaging(created.put.url, bytes);
      const first = await finalize(token, created.upload.id);
      const second = await finalize(token, created.upload.id);
      expect(second.id).toBe(first.id);
      expect(first.status).toBe('pending');
      expect(first.type).toBe('verify_upload');
      expect(JSON.stringify(first)).not.toMatch(/accounts\/|source\.bundle|X-Amz-/);
      const session = uploadSessionSchema.parse((await authed('GET', `/api/v1/uploads/${created.upload.id}`, token)).json());
      expect(session.state).toBe('validating');
      expect((await assetBody(token, asset.id)).headRevisionId).toBeNull();
      const stored = await pool.query('select * from upload_sessions');
      const queued = await pool.query('select id, type, status, payload, last_error from jobs');
      expect(JSON.stringify({ stored: stored.rows, queued: queued.rows })).not.toMatch(/X-Amz-|https?:\/\//i);
      expect(queued.rows.filter((row) => row.type === 'verify_upload')).toHaveLength(1);

      expect(await processDueJobs()).toBe(1);
      const done = jobSchema.parse((await authed('GET', `/api/v1/jobs/${first.id}`, token)).json());
      expect(done.status).toBe('succeeded');
      const published = uploadSessionSchema.parse(
        (await authed('GET', `/api/v1/uploads/${created.upload.id}`, token)).json(),
      );
      expect(published.state).toBe('published');
      const revisionId = (await assetBody(token, asset.id)).headRevisionId;
      expect(revisionId).toBeTruthy();
      const revision = revisionSchema.parse(
        (await authed('GET', `/api/v1/assets/${asset.id}/revisions/${revisionId}`, token)).json(),
      );
      expect(revision.sourceObjectKey).toBe(`accounts/${userId}/revisions/${revision.id}/source.bundle`);
      expect(await officialKeys(userId)).toEqual([revision.sourceObjectKey]);
      const compile = await pool.query<{ status: string }>(
        `select status from jobs where type = 'compile_artifact'`,
      );
      expect(compile.rows.map((row) => row.status)).toEqual(['pending']);

      const foreign = await authed('POST', `/api/v1/revisions/${revision.id}/download`, other.token);
      expect(foreign.statusCode).toBe(404);
      const own = await logged.inject({
        method: 'POST',
        url: `/api/v1/revisions/${revision.id}/download`,
        headers: { authorization: `Bearer ${token}` },
      });
      expect(own.statusCode).toBe(200);
      const download = revisionDownloadResponseSchema.parse(own.json());
      expect(lines.join('\n')).not.toContain(download.url);
      expect(lines.join('\n')).not.toMatch(/X-Amz-Signature/);
      expect(await readUrl(download.url)).toEqual(bytes);

      await putStaging(created.put.url, bundleBytes('replaced'));
      await finalize(token, created.upload.id);
      expect(await processDueJobs()).toBe(0);
      expect(await officialKeys(userId)).toEqual([revision.sourceObjectKey]);
      expect(await downloadBytes(token, revision.id)).toEqual(bytes);
    } finally {
      await logged.close();
      await sweep(userId);
    }
  }, 90_000);

  it('does not publish when the digest does not match or the bundle escapes', async () => {
    const { token, userId } = await patFor('ada');
    const asset = await createPromptAsset(token);
    const bytes = bundleBytes('digest');
    const created = await openUpload(token, asset.id, bytes, { contentDigest: 'ab'.repeat(32) });
    const escaped = encodeUstar([{ path: '../evil.txt', kind: 'file', bytes: Buffer.from('nope') }]);
    const secondAsset = await createPromptAsset(token, 'escape-probe');
    const escapeUpload = await openUpload(token, secondAsset.id, escaped);
    try {
      await putStaging(created.put.url, bytes);
      const digestJob = await finalize(token, created.upload.id);
      expect(await processDueJobs()).toBe(1);
      const digestResult = jobSchema.parse((await authed('GET', `/api/v1/jobs/${digestJob.id}`, token)).json());
      expect(digestResult.status).toBe('failed');
      expect(digestResult.lastError).toBe('DIGEST_MISMATCH');
      expect((await assetBody(token, asset.id)).headRevisionId).toBeNull();

      await putStaging(escapeUpload.put.url, escaped);
      const pathJob = await finalize(token, escapeUpload.upload.id);
      expect(await processDueJobs()).toBe(1);
      const pathResult = jobSchema.parse((await authed('GET', `/api/v1/jobs/${pathJob.id}`, token)).json());
      expect(pathResult.status).toBe('failed');
      expect(pathResult.lastError).toBe('PATH_REJECTED:parent-segment');
      expect(await officialKeys(userId)).toEqual([]);
    } finally {
      await sweep(userId);
    }
  }, 60_000);

  it('returns the publish conflict without moving head or keeping an official object', async () => {
    const { token, userId } = await patFor('ada');
    const asset = await createPromptAsset(token);
    const bytes = bundleBytes('conflict');
    const created = await openUpload(token, asset.id, bytes);
    try {
      await putStaging(created.put.url, bytes);
      const pending = await finalize(token, created.upload.id);
      const revision = await authed('POST', `/api/v1/assets/${asset.id}/revisions`, token, {
        baseRevisionId: null,
        content: promptContent('direct'),
      });
      expect(revision.statusCode).toBe(201);
      const winner = revisionSchema.parse(revision.json());
      expect(await processDueJobs()).toBe(1);
      const done = jobSchema.parse((await authed('GET', `/api/v1/jobs/${pending.id}`, token)).json());
      expect(done.status).toBe('failed');
      expect(done.lastError).toContain('CONFLICT');
      expect((await assetBody(token, asset.id)).headRevisionId).toBe(winner.id);
      expect(winner.sourceObjectKey).toBeNull();
      expect(await officialKeys(userId)).toEqual([]);
    } finally {
      await sweep(userId);
    }
  }, 60_000);
});

function bundleBytes(text: string): Buffer {
  return encodeUstar([{ path: 'notes/body.txt', kind: 'file', bytes: Buffer.from(text) }]);
}

function promptContent(body: string): unknown {
  return { kind: 'prompt', description: null, body, variables: [] };
}

async function openUpload(
  token: string,
  assetId: string,
  bytes: Buffer,
  override: { contentDigest?: string } = {},
): Promise<{ upload: { id: string }; put: { url: string } }> {
  const response = await authed('POST', '/api/v1/uploads', token, {
    assetId,
    baseRevisionId: null,
    contentDigest: override.contentDigest ?? sha256Bytes(bytes),
    byteLength: bytes.byteLength,
    fileCount: 1,
    content: promptContent('upload body'),
  });
  expect(response.statusCode, response.body).toBe(201);
  return response.json() as { upload: { id: string }; put: { url: string } };
}

async function finalize(token: string, uploadId: string): Promise<{ id: string; status: string; type: string }> {
  const response = await authed('POST', `/api/v1/uploads/${uploadId}/finalize`, token);
  expect(response.statusCode, response.body).toBe(202);
  return jobSchema.parse(response.json());
}

async function putStaging(url: string, bytes: Buffer): Promise<void> {
  const response = await fetch(url, {
    method: 'PUT',
    headers: { 'content-type': 'application/octet-stream' },
    body: bytes,
  });
  if (!response.ok) throw new Error(`staging PUT failed with ${response.status}`);
}

async function readUrl(url: string): Promise<Buffer> {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`download GET failed with ${response.status}`);
  return Buffer.from(await response.arrayBuffer());
}

async function downloadBytes(token: string, revisionId: string): Promise<Buffer> {
  const response = await authed('POST', `/api/v1/revisions/${revisionId}/download`, token);
  expect(response.statusCode, response.body).toBe(200);
  const body = revisionDownloadResponseSchema.parse(response.json());
  return readUrl(body.url);
}

async function officialKeys(userId: string): Promise<string[]> {
  const keys = await listObjectKeys(`accounts/${userId}/`);
  return keys.filter((key) => key.endsWith('/source.bundle')).sort();
}

async function sweep(userId: string): Promise<void> {
  const keys = [...(await listObjectKeys(`staging/${userId}/`)), ...(await listObjectKeys(`accounts/${userId}/`))];
  for (const key of keys) {
    if (key.endsWith('/source.bundle')) await deleteObject(key);
  }
}

async function headRevisionId(token: string, assetId: string): Promise<string> {
  const head = (await assetBody(token, assetId)).headRevisionId;
  expect(head).toBeTruthy();
  return head!;
}

async function assetBody(token: string, assetId: string): Promise<{ headRevisionId: string | null }> {
  const response = await authed('GET', `/api/v1/assets/${assetId}`, token);
  expect(response.statusCode, response.body).toBe(200);
  return assetSchema.parse(response.json());
}

async function createPromptAsset(token: string, slug = `probe-${randomUUID().slice(0, 8)}`): Promise<{ id: string }> {
  const response = await authed('POST', '/api/v1/assets', token, {
    kind: 'prompt',
    slug,
    title: 'Probe',
    description: null,
    tags: [],
    favorite: false,
    source: null,
  });
  expect(response.statusCode, response.body).toBe(201);
  return assetSchema.parse(response.json());
}

async function patFor(displayName: string): Promise<{ token: string; userId: string }> {
  await createAccount(displayName);
  const session = await login(displayName);
  const device = await authed('POST', '/api/v1/devices', session.token, { name: `${displayName}-mac` });
  expect(device.statusCode, device.body).toBe(201);
  const deviceId = (device.json() as { id: string }).id;
  const issued = await authed('POST', '/api/v1/auth/access-tokens', session.token, {
    deviceId,
    label: displayName,
  });
  expect(issued.statusCode, issued.body).toBe(201);
  const body = issued.json() as { token: string };
  return { token: body.token, userId: session.userId };
}

async function createAccount(displayName: string): Promise<void> {
  const { createAccount: insertAccount } = await import('../auth/auth.service.js');
  await insertAccount({ displayName, password });
}

async function login(displayName: string): Promise<{ token: string; userId: string }> {
  const response = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/login',
    payload: { displayName, password },
  });
  expect(response.statusCode, response.body).toBe(200);
  const body = response.json() as { token: string; account: { id: string } };
  return { token: body.token, userId: body.account.id };
}

async function authed(
  method: 'GET' | 'POST' | 'PATCH' | 'DELETE',
  url: string,
  token: string,
  payload?: unknown,
): Promise<Injected> {
  const headers = { authorization: `Bearer ${token}` };
  const response =
    payload === undefined
      ? await app.inject({ method, url, headers })
      : await app.inject({ method, url, headers, payload: payload as object });
  return { statusCode: response.statusCode, body: response.body, json: () => response.json() };
}

function publishedKeyGuess(): string {
  return `accounts/${randomUUID()}/revisions/${randomUUID()}/source.bundle`;
}

function runWorkerOnce(): Promise<{ code: number; stdout: string; stderr: string }> {
  const require = createRequire(import.meta.url);
  const tsxCli = path.join(path.dirname(require.resolve('tsx/package.json')), 'dist/cli.mjs');
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [tsxCli, 'src/worker.ts', '--once'], {
      cwd: serverRoot,
      env: { ...process.env, NODE_ENV: 'test' },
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
    child.on('close', (code) => resolve({ code: code ?? 1, stdout, stderr }));
  });
}
