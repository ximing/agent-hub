import { and, eq } from 'drizzle-orm';
import { db, type DbTx } from '../db/index.js';
import { assets, jobs, revisions, uploadSessions, type JobRow, type UploadSessionRow } from '../db/schema.js';
import { AppError } from '../errors.js';
import { enqueueJob } from './enqueue.js';
import { LeaseLost, UploadRejected } from './errors.js';
import { publicErrorText, retryDelayMs } from './queue-logic.js';
import { commitRevision } from '../revisions/revision.service.js';
import { parseRevisionContent } from '../revisions/content.js';
import { deleteObject, putVerifiedObject, readObject } from '../storage/client.js';
import { publishedObjectKey } from '../storage/keys.js';
import { digestEquals, inspectBundle, sha256Bytes } from '../uploads/bundle.js';

export async function verifyClaimedUpload(job: JobRow): Promise<void> {
  if (job.leaseId === null) return;
  try {
    await verifyHeldLease(job, job.leaseId);
  } catch (error) {
    if (error instanceof LeaseLost) return;
    await settleFailure(job, error);
  }
}

export async function commitPublishedUpload(job: JobRow, objectKey: string): Promise<'published' | 'conflict' | 'lost-lease'> {
  if (job.leaseId === null) return 'lost-lease';
  try {
    await publishTransaction(job, job.leaseId, objectKey);
    return 'published';
  } catch (error) {
    if (error instanceof LeaseLost) return 'lost-lease';
    if (error instanceof AppError && error.status === 409) {
      await recordConflict(job, job.leaseId);
      return 'conflict';
    }
    throw error;
  }
}

async function verifyHeldLease(job: JobRow, leaseId: string): Promise<void> {
  if (!(await heartbeat(job.id, leaseId))) throw new LeaseLost();
  const session = await loadSession(job);
  if (session.revisionId === null) throw new UploadRejected('REVISION_UNASSIGNED');
  const objectKey = publishedObjectKey(session.userId, session.revisionId);
  if (session.state === 'published') {
    await publishTransaction(job, leaseId, objectKey);
    return;
  }
  if (session.state !== 'validating') throw new UploadRejected(`SESSION_${session.state.toUpperCase()}`);
  const verified = await verifiedBytes(session, objectKey);
  if (!(await heartbeat(job.id, leaseId))) throw new LeaseLost();
  await ensureOfficialObject(objectKey, verified);
  if (!(await heartbeat(job.id, leaseId))) throw new LeaseLost();
  try {
    await publishTransaction(job, leaseId, objectKey);
  } catch (error) {
    if (error instanceof AppError && error.status === 409) {
      await deleteUnreferenced(objectKey);
      await recordConflict(job, leaseId);
      return;
    }
    throw error;
  }
}

async function verifiedBytes(session: UploadSessionRow, objectKey: string): Promise<Buffer> {
  const staging = await readObject(session.stagingKey);
  if (staging && acceptedBytes(staging, session)) return staging;
  const official = await readObject(objectKey);
  if (official && acceptedBytes(official, session)) return official;
  if (!staging) throw new UploadRejected('OBJECT_MISSING');
  throw new UploadRejected(rejectionReason(staging, session) ?? 'DIGEST_MISMATCH');
}

function acceptedBytes(bytes: Buffer, session: UploadSessionRow): boolean {
  return rejectionReason(bytes, session) === null;
}

function rejectionReason(bytes: Buffer, session: UploadSessionRow): string | null {
  if (bytes.byteLength !== session.byteLength) return 'LENGTH_MISMATCH';
  if (!digestEquals(sha256Bytes(bytes), session.contentDigest)) return 'DIGEST_MISMATCH';
  const inspected = inspectBundle(bytes);
  if (!inspected.ok) return `PATH_REJECTED:${inspected.reason}`;
  if (inspected.fileCount !== session.fileCount) return 'FILE_COUNT_MISMATCH';
  return null;
}

async function ensureOfficialObject(objectKey: string, verified: Buffer): Promise<void> {
  const existing = await readObject(objectKey);
  if (existing !== null) {
    if (!existing.equals(verified)) throw new UploadRejected('IMMUTABLE_OBJECT');
    return;
  }
  // Put the verified buffer. Never copy the mutable staging key.
  await putVerifiedObject(objectKey, verified);
  for (let attempt = 0; attempt < 5; attempt += 1) {
    const stored = await readObject(objectKey);
    if (stored?.equals(verified)) return;
    await new Promise((resolve) => setTimeout(resolve, 200));
  }
  throw new UploadRejected('OFFICIAL_OBJECT_MISMATCH');
}

async function publishTransaction(job: JobRow, leaseId: string, objectKey: string): Promise<void> {
  await db.transaction(async (tx) => {
    const running = await lockRunning(tx, job.id, leaseId);
    if (!running) throw new LeaseLost();
    const [session] = await tx
      .select()
      .from(uploadSessions)
      .where(and(eq(uploadSessions.id, uploadId(job)), eq(uploadSessions.userId, job.userId)))
      .for('update');
    if (!session || session.revisionId === null) throw new UploadRejected('REVISION_UNASSIGNED');
    if (session.state === 'published') {
      await markSucceeded(tx, job.id, leaseId);
      return;
    }
    const [asset] = await tx
      .select({ kind: assets.kind })
      .from(assets)
      .where(and(eq(assets.id, session.assetId), eq(assets.userId, job.userId)))
      .limit(1);
    if (!asset) throw new UploadRejected('ASSET_MISSING');
    if (asset.kind !== 'command' && asset.kind !== 'skill' && asset.kind !== 'prompt' && asset.kind !== 'rule') {
      throw new UploadRejected('ASSET_KIND');
    }
    const content = parseRevisionContent(asset.kind, session.content);
    await commitRevision(tx, job.userId, session.assetId, {
      id: session.revisionId,
      baseRevisionId: session.baseRevisionId,
      content,
      sourceObjectKey: objectKey,
    });
    const published = await tx
      .update(uploadSessions)
      .set({ state: 'published', publishedKey: objectKey, updatedAt: new Date() })
      .where(and(eq(uploadSessions.id, session.id), eq(uploadSessions.state, 'validating')))
      .returning({ id: uploadSessions.id });
    if (published.length === 0) throw new LeaseLost();
    await enqueueJob(tx, {
      userId: job.userId,
      type: 'compile_artifact',
      payload: { revisionId: session.revisionId, uploadSessionId: session.id },
    });
    await markSucceeded(tx, job.id, leaseId);
  });
}

async function recordConflict(job: JobRow, leaseId: string): Promise<void> {
  await db.transaction(async (tx) => {
    const failed = await tx
      .update(jobs)
      .set({
        status: 'failed',
        lastError: 'CONFLICT: The asset head does not match baseRevisionId.',
        updatedAt: new Date(),
      })
      .where(and(eq(jobs.id, job.id), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')))
      .returning({ id: jobs.id });
    if (failed.length === 0) return;
    await tx
      .update(uploadSessions)
      .set({ state: 'failed', updatedAt: new Date() })
      .where(and(eq(uploadSessions.id, uploadId(job)), eq(uploadSessions.userId, job.userId), eq(uploadSessions.state, 'validating')));
  });
}

async function settleFailure(job: JobRow, error: unknown): Promise<void> {
  const leaseId = job.leaseId;
  if (leaseId === null) return;
  const message = error instanceof UploadRejected ? error.message : publicErrorText(error);
  const terminal =
    error instanceof UploadRejected ||
    (error instanceof AppError && error.status < 500) ||
    retryDelayMs(job.attempts) === null;
  if (!terminal) {
    const delay = retryDelayMs(job.attempts);
    if (delay !== null) {
      const retried = await db
        .update(jobs)
        .set({
          status: 'pending',
          runAt: new Date(Date.now() + delay),
          lastError: message,
          updatedAt: new Date(),
        })
        .where(and(eq(jobs.id, job.id), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')))
        .returning({ id: jobs.id });
      if (retried.length > 0) return;
    }
  }
  await db.transaction(async (tx) => {
    const failed = await tx
      .update(jobs)
      .set({ status: 'failed', lastError: message, updatedAt: new Date() })
      .where(and(eq(jobs.id, job.id), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')))
      .returning({ id: jobs.id });
    if (failed.length === 0) return;
    await tx
      .update(uploadSessions)
      .set({ state: 'failed', updatedAt: new Date() })
      .where(
        and(
          eq(uploadSessions.id, uploadId(job)),
          eq(uploadSessions.userId, job.userId),
          eq(uploadSessions.state, 'validating'),
        ),
      );
  });
}

async function deleteUnreferenced(objectKey: string): Promise<void> {
  const [row] = await db
    .select({ id: revisions.id })
    .from(revisions)
    .where(eq(revisions.sourceObjectKey, objectKey))
    .limit(1);
  if (row) return;
  const existing = await readObject(objectKey);
  if (existing) await deleteObject(objectKey);
}

async function loadSession(job: JobRow): Promise<UploadSessionRow> {
  const [session] = await db
    .select()
    .from(uploadSessions)
    .where(and(eq(uploadSessions.id, uploadId(job)), eq(uploadSessions.userId, job.userId)))
    .limit(1);
  if (!session) throw new UploadRejected('SESSION_MISSING');
  return session;
}

function uploadId(job: JobRow): string {
  const payload = job.payload;
  if (typeof payload !== 'object' || payload === null || Array.isArray(payload)) throw new UploadRejected('PAYLOAD');
  const id = (payload as { uploadSessionId?: unknown }).uploadSessionId;
  if (typeof id !== 'string') throw new UploadRejected('PAYLOAD');
  return id;
}

async function heartbeat(jobId: string, leaseId: string): Promise<boolean> {
  const rows = await db
    .update(jobs)
    .set({ updatedAt: new Date() })
    .where(and(eq(jobs.id, jobId), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')))
    .returning({ id: jobs.id });
  return rows.length === 1;
}

async function lockRunning(tx: DbTx, jobId: string, leaseId: string): Promise<boolean> {
  const [row] = await tx
    .select({ id: jobs.id })
    .from(jobs)
    .where(and(eq(jobs.id, jobId), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')))
    .for('update');
  return row !== undefined;
}

async function markSucceeded(tx: DbTx, jobId: string, leaseId: string): Promise<void> {
  const rows = await tx
    .update(jobs)
    .set({ status: 'succeeded', lastError: null, updatedAt: new Date() })
    .where(and(eq(jobs.id, jobId), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')))
    .returning({ id: jobs.id });
  if (rows.length === 0) throw new LeaseLost();
}
