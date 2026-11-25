import { bindingManagementPageSchema, type BindingListQuery, type BindingManagementPage } from '@agent-hub/dto';
import { and, asc, count, eq, ilike, isNull, or, sql } from 'drizzle-orm';
import { db } from '../db/index.js';
import { assets, bindings, devices, deviceSubscriptions, projects, syncCounters } from '../db/schema.js';
import { AppError, notFound } from '../errors.js';
import { pageWindow, toIso } from '../http/parse.js';
import { toAsset } from '../assets/asset.service.js';
import { ilikeContainsPattern } from '../assets/asset-logic.js';
import { toBinding, toSubscription } from './deploy.service.js';

export async function listBindings(userId: string, query: BindingListQuery): Promise<BindingManagementPage> {
  const window = pageWindow(query);
  return db.transaction(async tx => {
    if (query.deviceId !== undefined) {
      const [device] = await tx.select({ id: devices.id }).from(devices).where(and(eq(devices.id, query.deviceId), eq(devices.userId, userId))).limit(1);
      if (!device) throw notFound('Device not found.');
    }
    if (query.projectId !== undefined) {
      const [project] = await tx.select({ id: projects.id }).from(projects).where(and(eq(projects.id, query.projectId), eq(projects.userId, userId))).limit(1);
      if (!project) throw notFound('Project not found.');
    }
    if (query.assetId !== undefined) {
      const [asset] = await tx.select({ id: assets.id }).from(assets).where(and(eq(assets.id, query.assetId), eq(assets.userId, userId))).limit(1);
      if (!asset) throw notFound('Asset not found.');
    }
    const [counter] = await tx.select().from(syncCounters).where(eq(syncCounters.userId, userId)).limit(1);
    const snapshotCursor = counter?.cursor ?? '0';
    if (query.snapshotCursor !== undefined && query.snapshotCursor !== snapshotCursor)
      throw new AppError(409, 'CONFLICT', 'Binding list changed. Reload from the first page.', { reason: 'BINDING_LIST_STALE' });
    const filters = [eq(bindings.userId, userId)];
    if (!query.includeDeleted) filters.push(isNull(bindings.tombstonedAt));
    if (query.scope !== undefined) filters.push(eq(bindings.scope, query.scope));
    if (query.assetId !== undefined) filters.push(eq(bindings.assetId, query.assetId));
    if (query.projectId !== undefined) filters.push(eq(bindings.projectId, query.projectId));
    if (query.enabled !== undefined) filters.push(query.enabled ? and(eq(bindings.enabled, true), isNull(bindings.tombstonedAt))! : or(eq(bindings.enabled, false), sql`${bindings.tombstonedAt} is not null`)!);
    if (query.product !== undefined) filters.push(sql`${bindings.targets} @> ${JSON.stringify([{ product: query.product }])}::jsonb`);
    if (query.assetKind !== undefined) filters.push(eq(assets.kind, query.assetKind));
    if (query.q) filters.push(or(ilike(assets.title, ilikeContainsPattern(query.q)), ilike(assets.slug, ilikeContainsPattern(query.q)))!);
    const predicate = and(...filters);
    const join = and(eq(assets.id, bindings.assetId), eq(assets.userId, userId));
    const [totalRow] = await tx.select({ total: count() }).from(bindings).leftJoin(assets, join).where(predicate);
    const rows = await tx.select({ binding: bindings, asset: assets, subscription: deviceSubscriptions }).from(bindings)
      .leftJoin(assets, join)
      .leftJoin(deviceSubscriptions, and(eq(deviceSubscriptions.bindingId, bindings.id), eq(deviceSubscriptions.userId, userId), query.deviceId === undefined ? sql`false` : eq(deviceSubscriptions.deviceId, query.deviceId)))
      .where(predicate).orderBy(asc(bindings.createdAt), asc(bindings.id)).offset(window.offset).limit(window.limit);
    const total = totalRow?.total ?? 0;
    return bindingManagementPageSchema.parse({
      items: rows.map(row => ({ binding: toBinding(row.binding), tombstonedAt: row.binding.tombstonedAt === null ? null : toIso(row.binding.tombstonedAt), resolvedRevisionId: row.binding.resolvedRevisionId, asset: row.asset ? toAsset(row.asset) : null, subscription: row.subscription ? toSubscription(row.subscription) : null })),
      total, nextCursor: window.offset + rows.length < total ? String(window.offset + rows.length) : null,
      deviceId: query.deviceId ?? null, snapshotCursor,
    });
  }, { isolationLevel: 'repeatable read', accessMode: 'read only' });
}
