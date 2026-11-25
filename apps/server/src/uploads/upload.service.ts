import { uploadSessionSchema, type AssetKind, type Job, type UploadSession } from '@agent-hub/dto';
import { and, eq } from 'drizzle-orm';
import { randomUUID } from 'node:crypto';
import { db, type DbTx } from '../db/index.js';
import { assertHostedContent } from '../assets/storage-mode-logic.js';
import { isUniqueViolation } from '../db/pg-error.js';
import { assets, idempotencyKeys, jobs, revisions, uploadSessions, type UploadSessionRow } from '../db/schema.js';
import { AppError, notFound } from '../errors.js';
import { toIso } from '../http/parse.js';
import type { CreateUploadRequest } from '../http/schemas.js';
import { enqueueJob } from '../jobs/enqueue.js';
import { toJob } from '../jobs/job.service.js';
import { sha256Hex } from '../revisions/canonical.js';
import { parseRevisionContent } from '../revisions/content.js';
import { presignPut } from '../storage/client.js';
import { publishedObjectKey, stagingObjectKey } from '../storage/keys.js';
import { BUNDLE_CONTENT_TYPE, PUT_URL_TTL_SECONDS } from './limits.js';

const FINALIZE_OPERATION = 'upload.finalize';

export async function createUpload(
  userId: string,
  input: CreateUploadRequest,
): Promise<{ upload: UploadSession; put: { method: 'PUT'; url: string; expiresAt: string; contentType: typeof BUNDLE_CONTENT_TYPE } }> {
  const asset = await findOwnedAsset(userId, input.assetId);
  if (!asset) throw notFound('Asset not found.');
  assertHostedContent(asset);
  const content = parseRevisionContent(asset.kind, input.content);
  if (input.baseRevisionId !== null) {
    const [base] = await db
      .select({ id: revisions.id })
      .from(revisions)
      .where(and(eq(revisions.id, input.baseRevisionId), eq(revisions.assetId, asset.id), eq(revisions.userId, userId)))
      .limit(1);
    if (!base) {
      throw new AppError(409, 'CONFLICT', 'baseRevisionId does not belong to this asset.', {
        headRevisionId: asset.headRevisionId,
      });
    }
  }
  const id = randomUUID();
  const stagingKey = stagingObjectKey(userId, id);
  const now = new Date();
  const expiresAt = new Date(now.getTime() + PUT_URL_TTL_SECONDS * 1000);
  const [row] = await db
    .insert(uploadSessions)
    .values({
      id,
      userId,
      assetId: asset.id,
      state: 'open',
      baseRevisionId: input.baseRevisionId,
      contentDigest: input.contentDigest,
      byteLength: input.byteLength,
      fileCount: input.fileCount,
      content,
      stagingKey,
      expiresAt,
      createdAt: now,
      updatedAt: now,
    })
    .returning();
  if (!row) throw new AppError(500, 'INTERNAL', 'Could not create upload session.', null);
  let url: string;
  try {
    url = await presignPut(stagingKey, PUT_URL_TTL_SECONDS);
  } catch {
    throw new AppError(500, 'INTERNAL', 'Could not sign an upload.', null);
  }
  return {
    upload: toUploadSession(row),
    put: { method: 'PUT', url, expiresAt: expiresAt.toISOString(), contentType: BUNDLE_CONTENT_TYPE },
  };
}

export async function getUpload(userId: string, uploadId: string): Promise<UploadSession> {
  const row = await findOwnedUpload(userId, uploadId);
  if (!row) throw notFound('Upload session not found.');
  return toUploadSession(row);
}

export async function finalizeUpload(userId: string, uploadId: string, idempotencyKey: string | null): Promise<Job> {
  const existing = await findOwnedUpload(userId, uploadId);
  if (!existing) throw notFound('Upload session not found.');
  if (existing.state === 'open' && existing.expiresAt.getTime() <= Date.now()) {
    await db
      .update(uploadSessions)
      .set({ state: 'expired', updatedAt: new Date() })
      .where(and(eq(uploadSessions.id, uploadId), eq(uploadSessions.userId, userId), eq(uploadSessions.state, 'open')));
    throw new AppError(409, 'CONFLICT', 'Upload session has expired.', null);
  }
  try {
    return await db.transaction((tx) => finalizeOpenUpload(tx, userId, uploadId, idempotencyKey));
  } catch (error) {
    if (idempotencyKey === null || !isUniqueViolation(error)) throw error;
    return db.transaction(async (tx) => {
      const replay = await replayFinalize(tx, userId, idempotencyKey, sha256Hex(uploadId));
      if (!replay) throw error;
      return replay;
    });
  }
}

export async function finalizeOpenUpload(
  tx: DbTx,
  userId: string,
  uploadId: string,
  idempotencyKey: string | null,
): Promise<Job> {
  const requestHash = sha256Hex(uploadId);
  if (idempotencyKey !== null) {
    const replay = await replayFinalize(tx, userId, idempotencyKey, requestHash);
    if (replay) return replay;
  }
  const [session] = await tx
    .select()
    .from(uploadSessions)
    .where(and(eq(uploadSessions.id, uploadId), eq(uploadSessions.userId, userId)))
    .for('update');
  if (!session) throw notFound('Upload session not found.');
  if (session.state === 'failed' || session.state === 'expired') {
    throw new AppError(409, 'CONFLICT', 'Upload session can no longer be finalized.', { state: session.state });
  }
  if (session.jobId !== null) {
    const job = await ownedJob(tx, userId, session.jobId);
    if (idempotencyKey !== null) await rememberFinalize(tx, userId, idempotencyKey, requestHash, job.id);
    return toJob(job);
  }
  if (session.state !== 'open') {
    throw new AppError(409, 'CONFLICT', 'Upload session can no longer be finalized.', { state: session.state });
  }
  const revisionId = randomUUID();
  publishedObjectKey(userId, revisionId);
  const job = await enqueueJob(tx, {
    userId,
    type: 'verify_upload',
    payload: { uploadSessionId: session.id },
  });
  const updated = await tx
    .update(uploadSessions)
    .set({
      state: 'validating',
      revisionId,
      jobId: job.id,
      updatedAt: new Date(),
    })
    .where(and(eq(uploadSessions.id, session.id), eq(uploadSessions.userId, userId), eq(uploadSessions.state, 'open')))
    .returning({ id: uploadSessions.id });
  if (updated.length === 0) throw new AppError(409, 'CONFLICT', 'Upload session can no longer be finalized.', null);
  if (idempotencyKey !== null) await rememberFinalize(tx, userId, idempotencyKey, requestHash, job.id);
  return toJob(job);
}

async function replayFinalize(tx: DbTx, userId: string, idempotencyKey: string, requestHash: string): Promise<Job | undefined> {
  const [existing] = await tx
    .select()
    .from(idempotencyKeys)
    .where(
      and(
        eq(idempotencyKeys.userId, userId),
        eq(idempotencyKeys.operation, FINALIZE_OPERATION),
        eq(idempotencyKeys.idempotencyKey, idempotencyKey),
      ),
    )
    .for('update');
  if (!existing) return undefined;
  if (existing.requestHash !== requestHash) {
    throw new AppError(409, 'IDEMPOTENCY_REPLAY', 'Idempotency key was already used for a different request.', null);
  }
  const jobId = readJobId(existing.response);
  return toJob(await ownedJob(tx, userId, jobId));
}

async function rememberFinalize(
  tx: DbTx,
  userId: string,
  idempotencyKey: string,
  requestHash: string,
  jobId: string,
): Promise<void> {
  await tx.insert(idempotencyKeys).values({
    userId,
    operation: FINALIZE_OPERATION,
    idempotencyKey,
    requestHash,
    response: { jobId },
  });
}

async function ownedJob(tx: DbTx, userId: string, jobId: string) {
  const [job] = await tx.select().from(jobs).where(and(eq(jobs.id, jobId), eq(jobs.userId, userId))).limit(1);
  if (!job) throw new AppError(409, 'IDEMPOTENCY_REPLAY', 'Idempotency key does not match a job.', null);
  return job;
}

function readJobId(value: unknown): string {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    throw new AppError(409, 'IDEMPOTENCY_REPLAY', 'Idempotency key does not match a job.', null);
  }
  const jobId = (value as { jobId?: unknown }).jobId;
  if (typeof jobId !== 'string') {
    throw new AppError(409, 'IDEMPOTENCY_REPLAY', 'Idempotency key does not match a job.', null);
  }
  return jobId;
}

async function findOwnedAsset(
  userId: string,
  assetId: string,
): Promise<{ id: string; kind: AssetKind; headRevisionId: string | null; storageMode: string } | undefined> {
  const [row] = await db
    .select({ id: assets.id, kind: assets.kind, headRevisionId: assets.headRevisionId, storageMode: assets.storageMode })
    .from(assets)
    .where(and(eq(assets.id, assetId), eq(assets.userId, userId)))
    .limit(1);
  if (!row) return undefined;
  if (row.kind !== 'command' && row.kind !== 'skill' && row.kind !== 'prompt' && row.kind !== 'rule') {
    throw new AppError(500, 'INTERNAL', 'Stored asset kind is invalid.', null);
  }
  return { id: row.id, kind: row.kind, headRevisionId: row.headRevisionId, storageMode: row.storageMode };
}

async function findOwnedUpload(userId: string, uploadId: string): Promise<UploadSessionRow | undefined> {
  const [row] = await db
    .select()
    .from(uploadSessions)
    .where(and(eq(uploadSessions.id, uploadId), eq(uploadSessions.userId, userId)))
    .limit(1);
  return row;
}

function toUploadSession(row: UploadSessionRow): UploadSession {
  return uploadSessionSchema.parse({
    id: row.id,
    userId: row.userId,
    state: row.state,
    baseRevisionId: row.baseRevisionId,
    contentDigest: row.contentDigest,
    byteLength: row.byteLength,
    fileCount: row.fileCount,
    expiresAt: toIso(row.expiresAt),
    createdAt: toIso(row.createdAt),
  });
}
