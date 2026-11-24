import { and, asc, eq, lte, sql } from 'drizzle-orm';
import { randomUUID } from 'node:crypto';
import { db } from '../db/index.js';
import { jobs, type JobRow } from '../db/schema.js';
import { WORKER_STUCK_MS } from '../uploads/limits.js';
import { publicErrorText } from './queue-logic.js';
import { cleanupClaimedObjects, enqueueCleanupForExpiredUploads } from './cleanup-objects.js';
import { compileClaimedArtifact } from './compile-artifact.js';
import { verifyClaimedUpload } from './verify-upload.js';

const CLAIM_LIMIT = 8;

export async function claimDueJobs(now = new Date(), limit = CLAIM_LIMIT): Promise<JobRow[]> {
  if (limit <= 0) return [];
  return db.transaction(async (tx) => {
    const candidates = await tx
      .select()
      .from(jobs)
      // compile_artifact stays pending until a compiler worker exists. Claiming it here would mark it running with no installable artifact.
      .where(
        and(
          eq(jobs.status, 'pending'),
          sql`${jobs.type} in ('verify_upload', 'compile_artifact', 'cleanup_objects')`,
          lte(jobs.runAt, sql`now()`),
        ),
      )
      .orderBy(asc(jobs.runAt), asc(jobs.id))
      .limit(limit)
      .for('update', { skipLocked: true });
    const claimed: JobRow[] = [];
    for (const candidate of candidates) {
      const leaseId = randomUUID();
      const [row] = await tx
        .update(jobs)
        .set({
          status: 'running',
          leaseId,
          attempts: candidate.attempts + 1,
          updatedAt: now,
        })
        .where(and(eq(jobs.id, candidate.id), eq(jobs.status, 'pending')))
        .returning();
      if (row) claimed.push(row);
    }
    return claimed;
  });
}

export async function recoverStuckJobs(now = new Date()): Promise<number> {
  const recovered = await db
    .update(jobs)
    .set({ status: 'pending', leaseId: null, runAt: now, updatedAt: now })
    .where(and(eq(jobs.status, 'running'), sql`${jobs.updatedAt} <= now() - (${WORKER_STUCK_MS} * interval '1 millisecond')`))
    .returning({ id: jobs.id });
  return recovered.length;
}

export async function markSucceededIfLease(jobId: string, leaseId: string): Promise<boolean> {
  const rows = await db
    .update(jobs)
    .set({ status: 'succeeded', lastError: null, updatedAt: new Date() })
    .where(and(eq(jobs.id, jobId), eq(jobs.leaseId, leaseId), eq(jobs.status, 'running')))
    .returning({ id: jobs.id });
  return rows.length === 1;
}

export async function processDueJobs(now = new Date()): Promise<number> {
  await enqueueCleanupForExpiredUploads(now);
  const claimed = await claimDueJobs(now);
  for (const job of claimed) {
    try {
      if (job.type === 'compile_artifact') await compileClaimedArtifact(job);
      else if (job.type === 'cleanup_objects') await cleanupClaimedObjects(job, now);
      else await verifyClaimedUpload(job);
    } catch (error) {
      console.error(JSON.stringify({ event: 'worker.job_failed', jobId: job.id, message: publicErrorText(error) }));
    }
  }
  return claimed.length;
}
