/**
 * Explicit live test harness, never imported by the server or ordinary Vitest.
 * NODE_ENV=test pnpm exec tsx src/test/native-installation.e2e.ts [--swift]
 * Uses an ephemeral loopback PostgreSQL container and the guarded test bucket.
 * Passwords and tokens remain in memory / child environment, never argv or files.
 */
import { ADDITIONAL_SKILL_AGENTS } from '@agent-hub/dto';
import assert from 'node:assert/strict';
import { randomUUID, createHash } from 'node:crypto';
import { spawn, type ChildProcess } from 'node:child_process';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { writeFile } from 'node:fs/promises';

const serverRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const repositoryRoot = path.resolve(serverRoot, '../..');
const useSwift = process.argv.includes('--swift');
assert.equal(process.env.NODE_ENV, 'test', 'Live harness requires explicit NODE_ENV=test');
const runID = randomUUID();
const pgContainer = `agenthub-install-e2e-${runID.slice(0, 8)}`;
const pgPassword = randomUUID() + randomUUID();
const password = randomUUID() + randomUUID();
const accountName = `install-e2e-${runID}`;
const secrets = new Set([password, pgPassword]);
let worker: ChildProcess | undefined;
let app: Awaited<ReturnType<(typeof import('../app.js'))['buildApp']>> | undefined;
let pool: (typeof import('../db/index.js'))['pool'] | undefined;
let userID: string | undefined;
let containerStarted = false;
let faultArmed = false;
let subscriptionFaults = 0;
let bindingPosts = 0;
const payloadChecks: unknown[] = [];
const sanitize = (text: string): string => {
  let result = text;
  for (const secret of secrets) result = result.replaceAll(secret, '[redacted]');
  return result.replace(/ah_pat_[A-Za-z0-9_-]+/g, '[redacted-pat]')
    .replace(/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/g, '[redacted-session]')
    .replace(/https?:\/\/\S*X-Amz-\S*/gi, '[redacted-object-url]');
};
async function command(executable: string, args: string[], env: NodeJS.ProcessEnv = process.env): Promise<string> {
  return new Promise((resolve, reject) => {
    const child = spawn(executable, args, { cwd: serverRoot, env, stdio: ['ignore', 'pipe', 'pipe'] });
    let output = '';
    child.stdout.on('data', (chunk: Buffer) => { output += chunk.toString(); });
    child.stderr.on('data', (chunk: Buffer) => { output += chunk.toString(); });
    child.on('error', reject);
    child.on('close', (code) => code === 0 ? resolve(output.trim()) : reject(new Error(`${executable} failed (${code}): ${sanitize(output)}`)));
  });
}
const sleep = async (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));
const hash = (bytes: Buffer | string): string => createHash('sha256').update(bytes).digest('hex');
async function stopWorker(): Promise<void> {
  if (!worker || worker.exitCode !== null) return;
  const active = worker;
  await new Promise<void>((resolve) => {
    const timer = setTimeout(() => { active.kill('SIGKILL'); resolve(); }, 10_000);
    active.once('close', () => { clearTimeout(timer); resolve(); });
    active.kill('SIGTERM');
  });
}

try {
  // Pin to the already-installed image ID. Never pull or use a floating latest.
  const image = await command('docker', ['image', 'inspect', 'postgres:16-alpine', '--format', '{{.Id}}']);
  assert.match(image, /^sha256:[a-f0-9]{64}$/);
  await command('docker', ['run', '--rm', '-d', '--name', pgContainer,
    '-e', 'POSTGRES_USER=agent_hub_test_user', '-e', 'POSTGRES_DB=agent_hub_test', '-e', 'POSTGRES_PASSWORD',
    '-p', '127.0.0.1::5432', image], { ...process.env, POSTGRES_PASSWORD: pgPassword });
  containerStarted = true;
  const port = await command('docker', ['inspect', '--format', '{{(index (index .NetworkSettings.Ports "5432/tcp") 0).HostPort}}', pgContainer]);
  process.env.PG_HOST = '127.0.0.1'; process.env.PG_PORT = port;
  process.env.PG_USER = 'agent_hub_test_user'; process.env.PG_DATABASE = 'agent_hub_test';
  process.env.PG_PASSWORD = pgPassword; process.env.PG_SSL = 'false'; process.env.LOG_LEVEL = 'silent';
  const { Pool } = await import('pg');
  const checking = new Pool({ host: '127.0.0.1', port: Number(port), user: 'agent_hub_test_user', password: pgPassword, database: 'agent_hub_test' });
  try {
    for (let retry = 0; ; retry++) {
      try { const result = await checking.query('select current_database() as name, current_user as username');
        assert.deepEqual(result.rows[0], { name: 'agent_hub_test', username: 'agent_hub_test_user' }); break; }
      catch (error) { if (retry >= 60) throw error; await sleep(250); }
    }
  } finally { await checking.end(); }
  const { config } = await import('../config.js');
  assert.equal(config.NODE_ENV, 'test'); assert.equal(config.ATTACHMENT_S3_BUCKET, 'agent-hub-test');
  assert.ok(!config.ATTACHMENT_S3_ENDPOINT.toLowerCase().includes('inwit'));
  assert.ok(!['unused', 'test', 'test-only', 'placeholder'].includes(config.ATTACHMENT_S3_ACCESS_KEY_ID));
  assert.ok(!['unused', 'test', 'test-only', 'placeholder'].includes(config.ATTACHMENT_S3_SECRET_ACCESS_KEY));
  secrets.add(config.ATTACHMENT_S3_ACCESS_KEY_ID); secrets.add(config.ATTACHMENT_S3_SECRET_ACCESS_KEY);
  const dbModule = await import('../db/index.js'); pool = dbModule.pool;
  const { applyMigrations } = await import('../db/migrator.js'); await applyMigrations();
  const { buildApp } = await import('../app.js'); app = await buildApp({ logger: false });
  const { principalFromToken } = await import('../auth/auth.service.js');
  app.addHook('preHandler', async (request, reply) => {
    if (/^\/api\/v1\/(deployment-plans|device-projects)/.test(request.url) && request.body) payloadChecks.push(request.body);
    if (!faultArmed || !userID) return;
    const header = request.headers.authorization;
    if (!header?.startsWith('Bearer ')) return;
    const principal = await principalFromToken(header.slice(7), 'pat');
    if (principal?.userId !== userID) return;
    if (request.method === 'POST' && request.url === '/api/v1/bindings') bindingPosts++;
    if (subscriptionFaults === 0 && request.method === 'PUT' && /\/subscriptions\//.test(request.url)) {
      subscriptionFaults++;
      return reply.status(503).send({ error: { code: 'E2E_SUBSCRIPTION_RETRY', message: 'isolated subscription retry', details: null } });
    }
  });
  const baseURL = await app.listen({ host: '127.0.0.1', port: 0 });
  async function request<T>(method: string, route: string, token: string | null, body?: unknown): Promise<T> {
    const response = await fetch(baseURL + route, { method, headers: {
      ...(token ? { authorization: `Bearer ${token}` } : {}),
      ...(body === undefined ? {} : { 'content-type': 'application/json' }), 'idempotency-key': randomUUID(),
    }, ...(body === undefined ? {} : { body: JSON.stringify(body) }) });
    const result = await response.json() as T & { error?: { code?: string } };
    if (!response.ok) throw new Error(`Live HTTP ${method} ${route} returned ${response.status} (${result.error?.code ?? 'unknown'})`);
    return result;
  }
  const opened = await request<{ token: string; account: { id: string } }>('POST', '/api/v1/auth/register', null,
    { displayName: accountName, password });
  userID = opened.account.id; secrets.add(opened.token);
  const device = await request<{ id: string }>('POST', '/api/v1/devices', opened.token, { name: 'isolated E2E preparation device' });
  const issued = await request<{ token: string }>('POST', '/api/v1/auth/access-tokens', opened.token, { deviceId: device.id, label: 'isolated E2E preparation' });
  const token = issued.token; secrets.add(token);
  const ready = await request<{ protocolVersion: number; exactRevisionCompile: boolean; nativeSkillTargets: { product: string; scope: string; logicalRoot: string; deploymentEnabled: boolean }[] }>('GET', '/api/v1/installation-readiness', token);
  assert.equal(ready.protocolVersion, 1); assert.equal(ready.exactRevisionCompile, true); assert.equal(ready.nativeSkillTargets.length, 8 + ADDITIONAL_SKILL_AGENTS.length * 2);
  const slug = `install-e2e-${runID.slice(0, 8)}`;
  const asset = await request<{ id: string }>('POST', '/api/v1/assets', token,
    { kind: 'skill', slug, title: 'Isolated native installation E2E', description: '中文 description 回归', tags: [], favorite: false, source: null });
  const files = [{ path: 'SKILL.md', text: `---\nname: ${slug}\ndescription: 中文说明：原生安装回归\n---\nSynthetic version one.\n` },
    { path: 'references/note.txt', text: 'Synthetic reference version one.\n' }];
  const { encodeUstar } = await import('../uploads/bundle.js');
  const archive = encodeUstar(files.map((file) => ({ path: file.path, kind: 'file' as const, bytes: Buffer.from(file.text) })));
  const content = { kind: 'skill', description: '中文说明：原生安装回归', requiredSemantics: {
    invocation: useSwift ? 'userOnly' : 'modelSelectable', toolAuthorization: false, subAgent: false, dynamicPreprocess: false,
  }, optionalExtensions: [], files: files.map((file) => ({ relativePath: file.path, byteLength: Buffer.byteLength(file.text), digest: hash(file.text),
    mediaType: file.path.endsWith('.md') ? 'text/markdown' : 'text/plain', executable: false, text: file.text })) };
  const upload = await request<{ upload: { id: string }; put: { url: string } }>('POST', '/api/v1/uploads', token,
    { assetId: asset.id, baseRevisionId: null, contentDigest: hash(archive), byteLength: archive.length, fileCount: files.length, content });
  const put = await fetch(upload.put.url, { method: 'PUT', headers: { 'content-type': 'application/octet-stream' }, body: archive });
  assert.equal(put.ok, true, 'real test-bucket presigned upload must succeed');
  const finalized = await request<{ id: string }>('POST', `/api/v1/uploads/${upload.upload.id}/finalize`, token);
  const require = createRequire(import.meta.url);
  const tsx = path.join(path.dirname(require.resolve('tsx/package.json')), 'dist/cli.mjs');
  worker = spawn(process.execPath, [tsx, 'src/worker.ts'], { cwd: serverRoot, env: { ...process.env, NODE_ENV: 'test' }, stdio: ['ignore', 'pipe', 'pipe'] });
  let workerOutput = '';
  worker.stdout?.on('data', (chunk: Buffer) => { workerOutput += chunk.toString(); });
  worker.stderr?.on('data', (chunk: Buffer) => { workerOutput += chunk.toString(); });
  async function waitJob(id: string): Promise<void> {
    const deadline = Date.now() + 120_000;
    while (Date.now() < deadline) {
      const job = await request<{ status: string }>('GET', `/api/v1/jobs/${id}`, token);
      if (job.status === 'succeeded') return;
      if (job.status === 'failed') throw new Error('isolated worker job failed');
      await sleep(350);
    }
    throw new Error('isolated worker did not finish within 120 seconds');
  }
  await waitJob(finalized.id);
  const published = await request<{ headRevisionId: string | null }>('GET', `/api/v1/assets/${asset.id}`, token);
  assert.ok(published.headRevisionId);
  const compiled = await request<{ id: string }>('POST', `/api/v1/assets/${asset.id}/revisions/${published.headRevisionId}/compile`, token);
  await waitJob(compiled.id);
  const artifact = await pool.query<{ id: string; digest: string }>('select id,digest from artifacts where user_id=$1 and revision_id=$2 order by created_at desc limit 1', [userID, published.headRevisionId]);
  assert.equal(artifact.rows.length, 1);
  const ticket = await request<{ artifactId: string; revisionId: string; digest: string; url: string }>('GET', `/api/v1/artifacts/${artifact.rows[0]!.id}/download`, token);
  const downloaded = await fetch(ticket.url);
  assert.equal(downloaded.ok, true);
  const envelope = await downloaded.json() as { layout: string; files: Record<string, string> };
  assert.equal(envelope.layout, 'tree'); assert.ok(envelope.files['SKILL.md']?.includes('中文说明'));
  assert.equal(Object.keys(envelope.files).length, 2);
  const actualDigest = hash(Object.keys(envelope.files).sort().map((file) => `${file} ${hash(envelope.files[file]!)}`).join('\n'));
  assert.equal(actualDigest, ticket.digest); assert.equal(ticket.revisionId, published.headRevisionId);
  console.log('LIVE_SERVER_E2E real loopback HTTP + isolated PostgreSQL + presigned test-S3 upload + independent worker + exact artifact download/digest passed');

  if (useSwift) {
    faultArmed = true;
    const swiftEnvironment: NodeJS.ProcessEnv = { ...process.env };
    for (const key of Object.keys(swiftEnvironment)) if (key.startsWith('ATTACHMENT_S3_') || key.startsWith('PG_')) delete swiftEnvironment[key];
    const child = spawn('swift', ['test', '--package-path', 'apps/macos', '--scratch-path', '/tmp/agenthub-install-e2e-build', '--filter', 'InstallationLiveTests.testRealHTTPWorkerAndS3InstallUpdateAndPin'], {
      cwd: repositoryRoot, env: { ...swiftEnvironment, AGENT_HUB_INSTALL_E2E_BASE_URL: baseURL, AGENT_HUB_INSTALL_E2E_ACCOUNT: accountName,
        AGENT_HUB_INSTALL_E2E_PASSWORD: password, AGENT_HUB_INSTALL_E2E_ASSET_ID: asset.id, AGENT_HUB_INSTALL_E2E_FAULT_SUBSCRIPTION_ONCE: 'true' }, stdio: ['ignore', 'pipe', 'pipe'],
    });
    let childOutput = '';
    child.stdout.on('data', (chunk: Buffer) => { childOutput += chunk.toString(); });
    child.stderr.on('data', (chunk: Buffer) => { childOutput += chunk.toString(); });
    const code = await new Promise<number>((resolve, reject) => { child.once('error', reject); child.once('close', (result) => resolve(result ?? 1)); });
    await writeFile('/tmp/agenthub-native-install-swift.log', sanitize(childOutput), { mode: 0o600 });
    assert.equal(code, 0, 'production installer live Swift test failed; see sanitized /tmp/agenthub-native-install-swift.log');
    assert.equal(subscriptionFaults, 1, 'live partial-failure retry must be exercised once');
    assert.ok(!/\/(?:Users|private\/var|var\/folders|tmp)\//.test(JSON.stringify(payloadChecks)), 'local absolute paths must not be sent in plan/mapping payloads');
    const receipts = await pool.query<{ count: string }>('select count(*) from deployment_receipts where user_id=$1 and phase in ($2,$3)', [userID, 'filesApplied', 'verified']);
    assert.ok(Number(receipts.rows[0]?.count ?? 0) >= 2, 'file installation must produce server receipts');
    console.log(`LIVE_INSTALL_E2E production client temp-home/project writes + update/pin + one subscription fault/retry passed; bindingPOSTs=${bindingPosts}`);
  }
  assert.ok(!/X-Amz-Signature|https?:\/\//i.test(workerOutput), 'worker diagnostics must not disclose signed URLs');
} finally {
  await stopWorker();
  if (userID) {
    const { listObjectKeys, deleteObject } = await import('../storage/client.js');
    for (const prefix of [`accounts/${userID}/`, `staging/${userID}/`]) {
      const keys = await listObjectKeys(prefix);
      for (const key of keys) { assert.ok(key.startsWith(prefix)); await deleteObject(key); }
    }
    if (pool) await pool.query('delete from users where id=$1', [userID]);
  }
  await app?.close(); await pool?.end();
  if (containerStarted) await command('docker', ['rm', '-f', pgContainer]);
  console.log('LIVE_INSTALL_E2E cleanup completed for dedicated test account objects and ephemeral PostgreSQL only');
}
