import type { SyncOp, SyncResource } from '@agent-hub/dto';
import { eq } from 'drizzle-orm';
import type { DbTx } from '../db/index.js';
import { syncChanges, syncCounters } from '../db/schema.js';
import { AppError } from '../errors.js';
import { incrementDecimal } from './plan-logic.js';

export interface SyncEventInput {
  resource: SyncResource;
  resourceId: string | null;
  revisionId: string | null;
  op: SyncOp;
}

/** Events store ids only. The counter row lock keeps one user's sequence contiguous. */
export async function appendSync(tx: DbTx, userId: string, event: SyncEventInput, occurredAt = new Date()): Promise<string> {
  await tx.insert(syncCounters).values({ userId, cursor: '0' }).onConflictDoNothing({ target: syncCounters.userId });
  const [counter] = await tx.select().from(syncCounters).where(eq(syncCounters.userId, userId)).for('update');
  if (!counter) throw new AppError(500, 'INTERNAL', 'Sync cursor is missing.', null);
  const sequence = incrementDecimal(counter.cursor);
  await tx.update(syncCounters).set({ cursor: sequence }).where(eq(syncCounters.userId, userId));
  await tx.insert(syncChanges).values({
    userId,
    sequence,
    resource: event.resource,
    resourceId: event.resourceId,
    revisionId: event.revisionId,
    op: event.op,
    occurredAt,
  });
  return sequence;
}
