import { jobSchema, type Job, type JsonValue } from '@agent-hub/dto';
import { and, eq } from 'drizzle-orm';
import { db } from '../db/index.js';
import { jobs, type JobRow } from '../db/schema.js';
import { notFound } from '../errors.js';
import { toIso } from '../http/parse.js';

export function toJob(row: JobRow): Job {
  return jobSchema.parse({
    id: row.id,
    userId: row.userId,
    type: row.type,
    status: row.status,
    payload: payloadRecord(row.payload),
    attempts: row.attempts,
    runAt: toIso(row.runAt),
    leaseId: row.leaseId,
    lastError: row.lastError,
    createdAt: toIso(row.createdAt),
    updatedAt: toIso(row.updatedAt),
  });
}

export async function getJob(userId: string, jobId: string): Promise<Job> {
  const [row] = await db
    .select()
    .from(jobs)
    .where(and(eq(jobs.id, jobId), eq(jobs.userId, userId)))
    .limit(1);
  if (!row) throw notFound('Job not found.');
  return toJob(row);
}

function payloadRecord(value: unknown): Record<string, JsonValue> {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    throw notFound('Job not found.');
  }
  return value as Record<string, JsonValue>;
}
