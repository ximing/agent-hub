import {
  pageSchema,
  revisionSchema,
  type AssetContent,
  type AssetKind,
  type Revision,
} from '@agent-hub/dto';
import { and, asc, desc, eq, isNull } from 'drizzle-orm';
import { db, type DbTx } from '../db/index.js';
import { artifacts, assets, revisions, type RevisionRow } from '../db/schema.js';
import { AppError, notFound } from '../errors.js';
import { toIso } from '../http/parse.js';
import { presignGet } from '../storage/client.js';
import { assertImmutableAccountKey, assertPublishedKey } from '../storage/keys.js';
import { GET_URL_TTL_SECONDS } from '../uploads/limits.js';
import { noteFollowLatestResolution } from '../deploy/follow-latest.js';
import { enqueueJob } from '../jobs/enqueue.js';
import { canonicalJson, sha256Hex } from './canonical.js';
import { parseRevisionContent } from './content.js';

const revisionPageSchema = pageSchema(revisionSchema);

export async function createRevision(
  userId: string,
  assetId: string,
  input: { baseRevisionId: string | null; content: unknown },
): Promise<Revision> {
  const existing = await findAssetKind(userId, assetId);
  if (!existing) throw notFound('Asset not found.');
  const content = parseRevisionContent(existing.kind, input.content);
  const created = await db.transaction(async (tx) => {
    const row = await commitRevision(tx, userId, assetId, {
      baseRevisionId: input.baseRevisionId,
      content,
      sourceObjectKey: null,
    });
    await enqueueJob(tx, {
      userId,
      type: 'compile_artifact',
      payload: { revisionId: row.id },
    });
    return row;
  });
  return toRevision(created);
}

export async function commitRevision(
  tx: DbTx,
  userId: string,
  assetId: string,
  input: {
    id?: string;
    baseRevisionId: string | null;
    content: AssetContent;
    sourceObjectKey: string | null;
  },
): Promise<RevisionRow> {
  const canonical = canonicalJson(input.content);
  const stored = JSON.parse(canonical) as AssetContent;
  const digest = sha256Hex(canonical);
  const manifest = manifestFor(stored);
  if (input.sourceObjectKey !== null) assertPublishedKey(input.sourceObjectKey);
  const [locked] = await tx
    .select()
    .from(assets)
    .where(and(eq(assets.id, assetId), eq(assets.userId, userId)))
    .for('update');
  if (!locked) throw notFound('Asset not found.');
  if ((locked.headRevisionId ?? null) !== input.baseRevisionId) {
    throw new AppError(409, 'CONFLICT', 'The asset head does not match baseRevisionId.', {
      headRevisionId: locked.headRevisionId,
    });
  }
  if (input.baseRevisionId !== null) {
    const [base] = await tx
      .select({ id: revisions.id })
      .from(revisions)
      .where(
        and(eq(revisions.id, input.baseRevisionId), eq(revisions.assetId, assetId), eq(revisions.userId, userId)),
      )
      .limit(1);
    if (!base) {
      throw new AppError(409, 'CONFLICT', 'baseRevisionId does not belong to this asset.', {
        headRevisionId: locked.headRevisionId,
      });
    }
  }
  const [row] = await tx
    .insert(revisions)
    .values({
      ...(input.id !== undefined ? { id: input.id } : {}),
      userId,
      assetId,
      kind: locked.kind,
      baseRevisionId: input.baseRevisionId,
      contentDigest: digest,
      sourceObjectKey: input.sourceObjectKey,
      manifest,
      content: stored,
    })
    .returning();
  if (!row) throw new AppError(500, 'INTERNAL', 'Could not create revision.', null);
  const headMatch =
    input.baseRevisionId === null ? isNull(assets.headRevisionId) : eq(assets.headRevisionId, input.baseRevisionId);
  const updated = await tx
    .update(assets)
    .set({ headRevisionId: row.id, updatedAt: new Date() })
    .where(and(eq(assets.id, assetId), eq(assets.userId, userId), headMatch))
    .returning({ id: assets.id });
  if (updated.length === 0) {
    throw new AppError(409, 'CONFLICT', 'The asset head does not match baseRevisionId.', {
      headRevisionId: locked.headRevisionId,
    });
  }
  await noteFollowLatestResolution(tx, userId, assetId, row.id);
  return row;
}


export async function listRevisions(
  userId: string,
  assetId: string,
  window: { offset: number; limit: number },
): Promise<{ items: Revision[]; nextCursor: string | null }> {
  const asset = await findAssetKind(userId, assetId);
  if (!asset) throw notFound('Asset not found.');
  const rows = await db
    .select()
    .from(revisions)
    .where(and(eq(revisions.assetId, assetId), eq(revisions.userId, userId)))
    .orderBy(asc(revisions.createdAt), asc(revisions.id))
    .offset(window.offset)
    .limit(window.limit + 1);
  const items = rows.slice(0, window.limit).map((row) => toRevision(row));
  const nextCursor = rows.length > window.limit ? String(window.offset + window.limit) : null;
  return revisionPageSchema.parse({ items, nextCursor });
}

export async function getRevision(userId: string, assetId: string, revisionId: string): Promise<Revision> {
  const [row] = await db
    .select()
    .from(revisions)
    .where(and(eq(revisions.id, revisionId), eq(revisions.assetId, assetId), eq(revisions.userId, userId)))
    .limit(1);
  if (!row) throw notFound('Revision not found.');
  return toRevision(row);
}

export async function createRevisionDownload(
  userId: string,
  revisionId: string,
): Promise<{ url: string; expiresAt: string }> {
  const [row] = await db
    .select({ sourceObjectKey: revisions.sourceObjectKey })
    .from(revisions)
    .where(and(eq(revisions.id, revisionId), eq(revisions.userId, userId)))
    .limit(1);
  if (!row) throw notFound('Revision not found.');
  if (row.sourceObjectKey === null) {
    throw new AppError(
      501,
      'UNSUPPORTED',
      'Object storage is not configured. This revision is stored in PostgreSQL and is not a published package.',
      null,
    );
  }
  assertPublishedKey(row.sourceObjectKey);
  let url: string;
  try {
    url = await presignGet(row.sourceObjectKey, GET_URL_TTL_SECONDS);
  } catch {
    throw new AppError(500, 'INTERNAL', 'Could not sign a download.', null);
  }
  return {
    url,
    expiresAt: new Date(Date.now() + GET_URL_TTL_SECONDS * 1000).toISOString(),
  };
}

export async function createArtifactDownload(
  userId: string,
  revisionId: string,
): Promise<{ url: string; expiresAt: string; digest: string }> {
  const [row] = await db
    .select({ objectKey: artifacts.objectKey, digest: artifacts.digest })
    .from(artifacts)
    .where(and(eq(artifacts.revisionId, revisionId), eq(artifacts.userId, userId)))
    .orderBy(desc(artifacts.createdAt))
    .limit(1);
  if (!row) throw new AppError(409, 'PENDING_COMPILATION', 'Revision has no compiled artifact.', null);
  assertImmutableAccountKey(row.objectKey);
  let url: string;
  try {
    url = await presignGet(row.objectKey, GET_URL_TTL_SECONDS);
  } catch {
    throw new AppError(500, 'INTERNAL', 'Could not sign a download.', null);
  }
  return {
    url,
    digest: row.digest,
    expiresAt: new Date(Date.now() + GET_URL_TTL_SECONDS * 1000).toISOString(),
  };
}

export async function getOwnedRevision(userId: string, revisionId: string): Promise<Revision | undefined> {
  const [row] = await db
    .select()
    .from(revisions)
    .where(and(eq(revisions.id, revisionId), eq(revisions.userId, userId)))
    .limit(1);
  if (!row) return undefined;
  return toRevision(row);
}

async function findAssetKind(userId: string, assetId: string): Promise<{ kind: AssetKind } | undefined> {
  const [row] = await db
    .select({ kind: assets.kind })
    .from(assets)
    .where(and(eq(assets.id, assetId), eq(assets.userId, userId)))
    .limit(1);
  if (!row) return undefined;
  if (row.kind !== 'command' && row.kind !== 'skill' && row.kind !== 'prompt' && row.kind !== 'rule') {
    throw new AppError(500, 'INTERNAL', 'Stored asset kind is invalid.', null);
  }
  return { kind: row.kind };
}

function manifestFor(content: AssetContent): Revision['manifest'] {
  if (content.kind !== 'skill' || !('files' in content)) return [];
  return content.files.map((file) => ({
    relativePath: file.relativePath,
    byteLength: file.byteLength,
    digest: file.digest,
    mediaType: file.mediaType,
    executable: file.executable,
  }));
}

export function toRevision(row: RevisionRow): Revision {
  return revisionSchema.parse({
    id: row.id,
    assetId: row.assetId,
    kind: row.kind,
    baseRevisionId: row.baseRevisionId,
    contentDigest: row.contentDigest,
    sourceObjectKey: row.sourceObjectKey,
    manifest: row.manifest,
    content: row.content,
    createdAt: toIso(row.createdAt),
  });
}
