import { db, type DbTx } from '../db/index.js';
import { jobs, type JobRow } from '../db/schema.js';
import { AppError } from '../errors.js';

export async function enqueueJob(
  tx: DbTx,
  input: { userId: string; type: string; payload: Record<string, string>; runAt?: Date },
): Promise<JobRow> {
  const [row] = await tx
    .insert(jobs)
    .values({
      userId: input.userId,
      type: input.type,
      status: 'pending',
      payload: input.payload,
      ...(input.runAt !== undefined ? { runAt: input.runAt } : {}),
    })
    .returning();
  if (!row) throw new AppError(500, 'INTERNAL', 'Could not enqueue job.', null);
  return row;
}

export async function enqueueJobNow(input: {
  userId: string;
  type: string;
  payload: Record<string, string>;
}): Promise<JobRow> {
  return db.transaction((tx) => enqueueJob(tx, input));
}
