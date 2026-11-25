import { compileFixture } from '@agent-hub/compiler';
import { createHash } from 'node:crypto';
import { and, eq } from 'drizzle-orm';
import { db } from '../db/index.js';
import { artifacts, assets, jobs, revisions, type JobRow } from '../db/schema.js';
import { canonicalJson } from '../revisions/canonical.js';
import { putVerifiedObject } from '../storage/client.js';
import { publishedObjectKey } from '../storage/keys.js';
import { enqueueJobNow } from './enqueue.js';
import { assertServerInstallable } from '../assets/storage-mode-logic.js';
import { notFound } from '../errors.js';

const ADAPTER_VERSION = '2026-11-22';

function sha256(value: Buffer | string): string {
  return createHash('sha256').update(value).digest('hex');
}

function treeDigest(files: Record<string, string>): string {
  const lines = Object.keys(files)
    .sort()
    .map((path) => `${path} ${sha256(files[path] ?? '')}`);
  return sha256(lines.join('\n'));
}

function packArtifact(
  slug: string,
  files: readonly { relativePath: string; text: string }[],
  canonical: Buffer,
): { digest: string; envelope: { layout: 'file' | 'tree'; text?: string; files?: Record<string, string> } } {
  if (files.length > 1 || files.some((file) => file.relativePath.includes('/'))) {
    const tree: Record<string, string> = {};
    const prefix = `${slug}/`;
    for (const file of files) {
      const path = file.relativePath.startsWith(prefix) ? file.relativePath.slice(prefix.length) : file.relativePath;
      tree[path] = file.text;
    }
    return { digest: treeDigest(tree), envelope: { layout: 'tree', files: tree } };
  }
  const text = files[0]?.text ?? canonical.toString('utf8');
  return { digest: sha256(text), envelope: { layout: 'file', text } };
}

export async function enqueueCompile(userId: string, revisionId: string): Promise<string> {
  const [asset] = await db.select({ storageMode: assets.storageMode }).from(revisions)
    .innerJoin(assets, eq(assets.id, revisions.assetId))
    .where(and(eq(revisions.id, revisionId), eq(revisions.userId, userId), eq(assets.userId, userId))).limit(1);
  if (!asset) throw notFound('Revision not found.');
  assertServerInstallable(asset);
  const job = await enqueueJobNow({
    userId,
    type: 'compile_artifact',
    payload: { revisionId },
  });
  return job.id;
}

export async function compileClaimedArtifact(job: JobRow): Promise<void> {
  const leaseId = job.leaseId;
  if (leaseId === null || job.type !== 'compile_artifact') return;
  try {
    await compileHeld(job, leaseId);
  } catch (error) {
    const message = error instanceof Error ? error.message : 'compile failed';
    await db
      .update(jobs)
      .set({ status: 'failed', lastError: message.slice(0, 400), updatedAt: new Date() })
      .where(and(eq(jobs.id, job.id), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')));
  }
}

async function compileHeld(job: JobRow, leaseId: string): Promise<void> {
  const payload = job.payload as { revisionId?: unknown };
  const revisionId = typeof payload.revisionId === 'string' ? payload.revisionId : '';
  const [revision] = await db
    .select()
    .from(revisions)
    .where(and(eq(revisions.id, revisionId), eq(revisions.userId, job.userId)))
    .limit(1);
  if (!revision) throw new Error('REVISION_MISSING');
  const [asset] = await db
    .select()
    .from(assets)
    .where(and(eq(assets.id, revision.assetId), eq(assets.userId, job.userId)))
    .limit(1);
  if (!asset) throw new Error('ASSET_MISSING');
  assertServerInstallable(asset);

  const canonical = Buffer.from(canonicalJson(revision.content), 'utf8');
  if (revision.sourceObjectKey === null) {
    const sourceKey = publishedObjectKey(job.userId, revision.id);
    await putVerifiedObject(sourceKey, canonical);
    await db
      .update(revisions)
      .set({ sourceObjectKey: sourceKey })
      .where(and(eq(revisions.id, revision.id), eq(revisions.userId, job.userId)));
  }

  const shaped = compileFixture({
    product: 'claude',
    assetKind: asset.kind,
    scope: 'user',
    slug: asset.slug,
    content: revision.content,
  });
  if (asset.kind !== 'prompt' && shaped.files.length === 0) {
    const message = shaped.diagnostics.map((item) => item.message).join(' ') || 'Compiler produced no files.';
    throw new Error(message);
  }
  const packed = packArtifact(asset.slug, shaped.files, canonical);
  const body = Buffer.from(JSON.stringify(packed.envelope), 'utf8');
  const digest = packed.digest;
  const objectKey = `accounts/${job.userId}/revisions/${revision.id}/artifacts/${digest}.bundle`;
  const [existing] = await db
    .select({ id: artifacts.id })
    .from(artifacts)
    .where(and(eq(artifacts.revisionId, revision.id), eq(artifacts.digest, digest)))
    .limit(1);
  if (!existing) {
    await putVerifiedObject(objectKey, body);
    await db.insert(artifacts).values({
      userId: job.userId,
      revisionId: revision.id,
      adapterVersion: ADAPTER_VERSION,
      profileKey: `claude:${asset.kind}`,
      digest,
      objectKey,
    });
  }
  await db
    .update(jobs)
    .set({ status: 'succeeded', lastError: null, updatedAt: new Date() })
    .where(and(eq(jobs.id, job.id), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')));
}
