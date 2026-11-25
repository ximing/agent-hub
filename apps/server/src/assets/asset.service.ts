import { assetSchema, externalReferenceRequestSchema, type Asset } from '@agent-hub/dto';
import { and, desc, eq, sql } from 'drizzle-orm';
import { db } from '../db/index.js';
import { isUniqueViolation } from '../db/pg-error.js';
import { assets, type AssetRow } from '../db/schema.js';
import { AppError, notFound } from '../errors.js';
import { toIso } from '../http/parse.js';
import type { CreateAssetRequest, ListAssetsQuery, UpdateAssetRequest } from '../http/schemas.js';
import { appendSync } from '../deploy/sync-store.js';
import { ilikeContainsPattern } from './asset-logic.js';

export async function createAsset(userId: string, input: CreateAssetRequest): Promise<Asset> {
  try {
    return await db.transaction(async tx => {
      const [row] = await tx
        .insert(assets)
        .values({
          userId,
          kind: input.kind,
          storageMode: input.storageMode,
          externalReference: input.externalReference ?? null,
          slug: input.slug,
          title: input.title,
          description: input.description ?? null,
          tags: input.tags ?? [],
          favorite: input.favorite ?? false,
          sourceName: input.source?.name ?? null,
          sourceExternalId: input.source?.externalId ?? null,
        })
        .returning();
      if (!row) throw new AppError(500, 'INTERNAL', 'Could not create asset.', null);
      await appendSync(tx, userId, { resource: 'asset', resourceId: row.id, revisionId: null, op: 'upsert' });
      return toAsset(row);
    });
  } catch (error) {
    if (error instanceof AppError) throw error;
    if (isUniqueViolation(error)) throw new AppError(409, 'CONFLICT', 'Slug is already taken.', { field: 'slug' });
    throw error;
  }
}

export async function getAsset(userId: string, id: string): Promise<Asset> {
  const row = await findOwnedAsset(userId, id);
  if (!row) throw notFound('Asset not found.');
  return toAsset(row);
}

export async function updateAsset(userId: string, id: string, input: UpdateAssetRequest): Promise<Asset> {
  const patch: Partial<typeof assets.$inferInsert> = { updatedAt: new Date() };
  if (input.slug !== undefined) patch.slug = input.slug;
  if (input.title !== undefined) patch.title = input.title;
  if (input.description !== undefined) patch.description = input.description;
  if (input.tags !== undefined) patch.tags = input.tags;
  if (input.favorite !== undefined) patch.favorite = input.favorite;
  if (input.source !== undefined) {
    patch.sourceName = input.source?.name ?? null;
    patch.sourceExternalId = input.source?.externalId ?? null;
  }
  try {
    return await db.transaction(async tx => {
      if (input.externalReference !== undefined) {
        const [existing] = await tx.select().from(assets)
          .where(and(eq(assets.id, id), eq(assets.userId, userId))).for('update');
        if (!existing) throw notFound('Asset not found.');
        if (existing.storageMode !== 'externalReference' || existing.externalReference === null) {
          throw new AppError(400, 'VALIDATION', 'Only external references can update reference metadata.', null);
        }
        patch.externalReference = externalReferenceRequestSchema.parse({ ...existing.externalReference, ...input.externalReference });
      }
      const [row] = await tx.update(assets).set(patch)
        .where(and(eq(assets.id, id), eq(assets.userId, userId))).returning();
      if (!row) throw notFound('Asset not found.');
      await appendSync(tx, userId, { resource: 'asset', resourceId: row.id, revisionId: row.headRevisionId, op: 'upsert' });
      return toAsset(row);
    });
  } catch (error) {
    if (error instanceof AppError) throw error;
    if (isUniqueViolation(error)) throw new AppError(409, 'CONFLICT', 'Slug is already taken.', { field: 'slug' });
    throw error;
  }
}

export async function deleteAsset(userId: string, id: string): Promise<void> {
  await db.transaction(async tx => {
    const deleted = await tx.delete(assets).where(and(eq(assets.id, id), eq(assets.userId, userId))).returning({ id: assets.id });
    if (deleted.length === 0) throw notFound('Asset not found.');
    await appendSync(tx, userId, { resource: 'asset', resourceId: id, revisionId: null, op: 'delete' });
  });
}

export async function listAssets(
  userId: string,
  query: ListAssetsQuery,
  window: { offset: number; limit: number },
): Promise<{ items: Asset[]; nextCursor: string | null }> {
  const filters = [eq(assets.userId, userId)];
  if (query.kind !== undefined) filters.push(eq(assets.kind, query.kind));
  if (query.storageMode !== undefined) filters.push(eq(assets.storageMode, query.storageMode));
  if (query.favorite !== undefined) filters.push(eq(assets.favorite, query.favorite === 'true'));
  if (query.tag !== undefined) filters.push(sql`${query.tag} = any(${assets.tags})`);
  if (query.q !== undefined) filters.push(searchFilter(query.q));
  const rows = await db
    .select()
    .from(assets)
    .where(and(...filters))
    .orderBy(desc(assets.updatedAt), desc(assets.id))
    .offset(window.offset)
    .limit(window.limit + 1);
  const page = rows.slice(0, window.limit).map((row) => toAsset(row));
  const nextCursor = rows.length > window.limit ? String(window.offset + window.limit) : null;
  return { items: page, nextCursor };
}

export async function findOwnedAsset(userId: string, id: string): Promise<AssetRow | undefined> {
  const [row] = await db
    .select()
    .from(assets)
    .where(and(eq(assets.id, id), eq(assets.userId, userId)))
    .limit(1);
  return row;
}

function searchFilter(term: string) {
  const pattern = ilikeContainsPattern(term);
  const escapeChar = '\\';
  return sql`(
    ${assets.title} ILIKE ${pattern} ESCAPE ${escapeChar}
    OR coalesce(${assets.description}, '') ILIKE ${pattern} ESCAPE ${escapeChar}
    OR exists (
      select 1
      from revisions
      where revisions.id = ${assets.headRevisionId}
        and revisions.user_id = ${assets.userId}
        and (
          coalesce(revisions.content->>'body', '') ILIKE ${pattern} ESCAPE ${escapeChar}
          OR coalesce(revisions.content->>'description', '') ILIKE ${pattern} ESCAPE ${escapeChar}
          OR exists (
            select 1
            from jsonb_array_elements(
              case
                when jsonb_typeof(revisions.content->'files') = 'array' then revisions.content->'files'
                else '[]'::jsonb
              end
            ) as file
            where coalesce(file->>'text', '') ILIKE ${pattern} ESCAPE ${escapeChar}
          )
        )
    )
  )`;
}

export function toAsset(row: AssetRow): Asset {
  return assetSchema.parse({
    id: row.id,
    kind: row.kind,
    storageMode: row.storageMode,
    externalReference: row.externalReference,
    slug: row.slug,
    title: row.title,
    description: row.description,
    tags: row.tags,
    favorite: row.favorite,
    headRevisionId: row.headRevisionId,
    source:
      row.sourceName === null
        ? null
        : {
            name: row.sourceName,
            externalId: row.sourceExternalId,
          },
    createdAt: toIso(row.createdAt),
    updatedAt: toIso(row.updatedAt),
  });
}
