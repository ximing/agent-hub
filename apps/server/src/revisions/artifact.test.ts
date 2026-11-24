import Fastify from 'fastify';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { registerErrorHandler } from '../plugins/error-handler.js';
import { registerArtifactRoutes } from './artifact.routes.js';
import { registerRevisionRoutes } from './revision.routes.js';
import { createExactArtifactDownload, type ArtifactDownloadDependencies, type ExactArtifactRow } from './artifact.service.js';

// Retain the real bearer parsing/PAT prehandler; only replace database-dependent token/device lookup.
vi.mock('../auth/auth.service.js', () => ({ principalFromToken: vi.fn(async (token: string, mode: string) => {
  if (token !== 'test-pat' || mode !== 'pat') return undefined;
  return { userId: USER, kind: 'pat', deviceId: null, accessTokenId: ARTIFACT };
}) }));
vi.mock('../devices/device.service.js', () => ({ touchDevice: vi.fn() }));
vi.mock('./revision.service.js', () => ({
  createArtifactDownload: vi.fn(async () => ({ url: 'https://objects.test/legacy', digest: DIGEST, expiresAt: '2030-01-01T00:05:00.000Z' })),
  createRevision: vi.fn(), createRevisionDownload: vi.fn(), getRevision: vi.fn(), listRevisions: vi.fn(),
}));

const USER = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const REVISION = '33333333-3333-4333-8333-333333333333';
const ARTIFACT = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const LATEST = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const DIGEST = 'a'.repeat(64);
const row = (id = ARTIFACT): ExactArtifactRow => {
  const digest = id === LATEST ? 'b'.repeat(64) : DIGEST;
  return { id, userId: USER, revisionId: REVISION, digest,
    objectKey: `accounts/${USER}/revisions/${REVISION}/artifacts/${digest}.bundle` };
};
function deps(rows = [row(), row(LATEST)]): ArtifactDownloadDependencies {
  return {
    findOwnedArtifact: vi.fn(async (user, id) => rows.find((item) => item.userId === user && item.id === id)),
    sign: vi.fn(async () => 'https://objects.test/old.bundle?signature=test'),
    now: () => new Date('2030-01-01T00:00:00Z'),
  };
}
const apps: ReturnType<typeof Fastify>[] = [];
afterEach(async () => { await Promise.all(apps.splice(0).map((app) => app.close())); });
function appFor(dependencies: ArtifactDownloadDependencies) {
  const app = Fastify({ logger: false });
  apps.push(app);
  registerErrorHandler(app);
  registerArtifactRoutes(app, (user, id) => createExactArtifactDownload(user, id, dependencies));
  return app;
}

describe('GET exact artifact ticket (injected repository and signer; no PG/S3)', () => {
  it.each([undefined, 'Bearer session-token', 'Bearer invalid'])('requires PAT: %s', async (authorization) => {
    const dependencies = deps();
    const response = await appFor(dependencies).inject({ method: 'GET', url: `/api/v1/artifacts/${ARTIFACT}/download`,
      headers: authorization ? { authorization } : {} });
    expect(response.statusCode).toBe(401);
    expect(response.headers['cache-control']).toBe('no-store');
    expect(response.json()).toMatchObject({ error: { code: 'UNAUTHENTICATED', details: null } });
    expect(dependencies.findOwnedArtifact).not.toHaveBeenCalled();
    expect(dependencies.sign).not.toHaveBeenCalled();
  });
  it('selects the precise older artifact and returns all five fields with no-store', async () => {
    const dependencies = deps();
    const response = await appFor(dependencies).inject({ method: 'GET', url: `/api/v1/artifacts/${ARTIFACT}/download`,
      headers: { authorization: 'Bearer test-pat' } });
    expect(response.statusCode).toBe(200);
    expect(response.headers['cache-control']).toBe('no-store');
    expect(response.json()).toEqual({ artifactId: ARTIFACT, revisionId: REVISION, digest: DIGEST,
      url: 'https://objects.test/old.bundle?signature=test', expiresAt: '2030-01-01T00:05:00.000Z' });
    expect(dependencies.findOwnedArtifact).toHaveBeenCalledWith(USER, ARTIFACT);
    expect(dependencies.sign).toHaveBeenCalledWith(row().objectKey, 300);
  });
  it.each([{ rows: [] }, { rows: [{ ...row(), userId: OTHER }] }])('returns NOT_FOUND without signing absent/other-user artifacts', async ({ rows }) => {
    const dependencies = deps(rows);
    const response = await appFor(dependencies).inject({ method: 'GET', url: `/api/v1/artifacts/${ARTIFACT}/download`,
      headers: { authorization: 'Bearer test-pat' } });
    expect(response.statusCode).toBe(404);
    expect(response.json()).toMatchObject({ error: { code: 'NOT_FOUND', details: null } });
    expect(dependencies.sign).not.toHaveBeenCalled();
  });
  it('validates the path id before repository access', async () => {
    const dependencies = deps();
    const response = await appFor(dependencies).inject({ method: 'GET', url: '/api/v1/artifacts/latest/download',
      headers: { authorization: 'Bearer test-pat' } });
    expect(response.statusCode).toBe(400);
    expect(response.json().error.code).toBe('VALIDATION');
    expect(dependencies.sign).not.toHaveBeenCalled();
  });
  it.each([
    'staging/a/b/source.bundle',
    `accounts/${USER}/revisions/${REVISION}/source.bundle`,
    `accounts/${OTHER}/revisions/${REVISION}/artifacts/${DIGEST}.bundle`,
    `accounts/${USER}/revisions/${OTHER}/artifacts/${DIGEST}.bundle`,
    `accounts/${USER}/revisions/${REVISION}/artifacts/${'b'.repeat(64)}.bundle`,
  ])('refuses the actual stored object key %s before signing', async (objectKey) => {
    const dependencies = deps([{ ...row(), objectKey }]);
    await expect(createExactArtifactDownload(USER, ARTIFACT, dependencies)).rejects.toThrow();
    expect(dependencies.sign).not.toHaveBeenCalled();
  });
  it('defends against a repository returning another user or artifact with the same digest', async () => {
    for (const wrong of [{ ...row(), userId: OTHER }, { ...row(), id: LATEST }]) {
      const dependencies = deps();
      dependencies.findOwnedArtifact = vi.fn(async () => wrong);
      await expect(createExactArtifactDownload(USER, ARTIFACT, dependencies)).rejects.toMatchObject({ status: 404, code: 'NOT_FOUND' });
      expect(dependencies.sign).not.toHaveBeenCalled();
    }
  });
  it('preserves the existing INTERNAL wire error when signing fails', async () => {
    const dependencies = deps();
    dependencies.sign = vi.fn(async () => { throw new Error('private storage detail'); });
    const response = await appFor(dependencies).inject({ method: 'GET', url: `/api/v1/artifacts/${ARTIFACT}/download`,
      headers: { authorization: 'Bearer test-pat' } });
    expect(response.statusCode).toBe(500);
    expect(response.json()).toEqual({ error: { code: 'INTERNAL', message: 'Could not sign a download.', details: null } });
  });
  it('leaves the legacy revision artifact response shape compatible', async () => {
    const app = appFor(deps());
    registerRevisionRoutes(app);
    const response = await app.inject({ method: 'POST', url: `/api/v1/revisions/${REVISION}/artifact`,
      headers: { authorization: 'Bearer test-pat' } });
    expect(response.statusCode).toBe(200);
    expect(response.json()).toEqual({ url: 'https://objects.test/legacy', digest: DIGEST, expiresAt: '2030-01-01T00:05:00.000Z' });
  });
});
