import { revisionSelectorSchema } from '@agent-hub/dto';
import { and, eq, isNull } from 'drizzle-orm';
import type { DbTx } from '../db/index.js';
import { bindings } from '../db/schema.js';
import { incrementDecimal } from './plan-logic.js';
import { appendSync } from './sync-store.js';

/**
 * Follow-latest resolution is a desired-generation change.
 * The bump is committed in the same transaction as the new asset head.
 */
export async function noteFollowLatestResolution(
  tx: DbTx,
  userId: string,
  assetId: string,
  revisionId: string,
): Promise<void> {
  const rows = await tx
    .select()
    .from(bindings)
    .where(and(eq(bindings.userId, userId), eq(bindings.assetId, assetId), isNull(bindings.tombstonedAt)))
    .for('update');
  for (const row of rows) {
    const selector = revisionSelectorSchema.parse(row.revisionSelector);
    if (selector.kind !== 'followLatest') continue;
    if (row.resolvedRevisionId === revisionId) continue;
    await tx
      .update(bindings)
      .set({
        generation: incrementDecimal(row.generation),
        resolvedRevisionId: revisionId,
        updatedAt: new Date(),
      })
      .where(eq(bindings.id, row.id));
    await appendSync(tx, userId, {
      resource: 'binding',
      resourceId: row.id,
      revisionId,
      op: 'upsert',
    });
  }
}
