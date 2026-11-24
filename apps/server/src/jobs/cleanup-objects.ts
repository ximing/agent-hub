import { and, eq, lte, sql } from 'drizzle-orm';
import { db } from '../db/index.js';
import { jobs, uploadSessions, type JobRow } from '../db/schema.js';
import { deleteObject } from '../storage/client.js';
import { deletableStagingKey, shouldExpireOpenUpload } from './cleanup-logic.js';
import { enqueueJobNow } from './enqueue.js';

/** Skip a new sweep while one is active or a recent failure is still cooling down. */
export async function enqueueCleanupForExpiredUploads(now = new Date()): Promise<number> {
  const expired = await db
    .selectDistinct({ userId: uploadSessions.userId })
    .from(uploadSessions)
    .where(and(eq(uploadSessions.state, 'open'), lte(uploadSessions.expiresAt, now)));
  let enqueued = 0;
  for (const row of expired) {
    const [busy] = await db
      .select({ id: jobs.id })
      .from(jobs)
      .where(
        and(
          eq(jobs.userId, row.userId),
          eq(jobs.type, 'cleanup_objects'),
          sql`(
            ${jobs.status} in ('pending', 'running')
            or (${jobs.status} = 'failed' and ${jobs.updatedAt} > now() - interval '5 minutes')
          )`,
        ),
      )
      .limit(1);
    if (busy) continue;
    await enqueueJobNow({ userId: row.userId, type: 'cleanup_objects', payload: {} });
    enqueued += 1;
  }
  return enqueued;
}

export async function cleanupClaimedObjects(job: JobRow, now = new Date()): Promise<void> {
  const leaseId = job.leaseId;
  if (leaseId === null || job.type !== 'cleanup_objects') return;
  try {
    const sessions = await db
      .select()
      .from(uploadSessions)
      .where(and(eq(uploadSessions.userId, job.userId), eq(uploadSessions.state, 'open'), lte(uploadSessions.expiresAt, now)));
    for (const session of sessions) {
      if (!shouldExpireOpenUpload(session.state, session.expiresAt, now)) continue;
      const key = deletableStagingKey(session.userId, session.id, session.stagingKey);
      if (key) await deleteObject(key);
      await db
        .update(uploadSessions)
        .set({ state: 'expired', updatedAt: now })
        .where(and(eq(uploadSessions.id, session.id), eq(uploadSessions.userId, job.userId), eq(uploadSessions.state, 'open')));
    }
    await db
      .update(jobs)
      .set({ status: 'succeeded', lastError: null, updatedAt: new Date() })
      .where(and(eq(jobs.id, job.id), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')));
  } catch (error) {
    const message = error instanceof Error ? error.message : 'cleanup failed';
    await db
      .update(jobs)
      .set({ status: 'failed', lastError: message.slice(0, 400), updatedAt: new Date() })
      .where(and(eq(jobs.id, job.id), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')));
  }
}
