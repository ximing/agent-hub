import { artifactDownloadTicketSchema, type ArtifactDownloadTicket } from '@agent-hub/dto';
import { and, eq } from 'drizzle-orm';
import { artifacts } from '../db/schema.js';
import { AppError, notFound } from '../errors.js';
import { assertImmutableAccountKey } from '../storage/keys.js';
import { GET_URL_TTL_SECONDS } from '../uploads/limits.js';

export interface ExactArtifactRow {
  id: string;
  userId: string;
  revisionId: string;
  objectKey: string;
  digest: string;
}

export interface ArtifactDownloadDependencies {
  findOwnedArtifact(userId: string, artifactId: string): Promise<ExactArtifactRow | undefined>;
  sign(key: string, ttlSeconds: number): Promise<string>;
  now(): Date;
}

const production: ArtifactDownloadDependencies = {
  async findOwnedArtifact(userId, artifactId) {
    const { db } = await import('../db/index.js');
    const [row] = await db.select().from(artifacts)
      .where(and(eq(artifacts.userId, userId), eq(artifacts.id, artifactId))).limit(1);
    return row;
  },
  async sign(key, ttl) {
    const { presignGet } = await import('../storage/client.js');
    return presignGet(key, ttl);
  },
  now: () => new Date(),
};

export async function createExactArtifactDownload(
  userId: string, artifactId: string, dependencies: ArtifactDownloadDependencies = production,
): Promise<ArtifactDownloadTicket> {
  const row = await dependencies.findOwnedArtifact(userId, artifactId);
  // Defense in depth for repository adapters: never sign another identity, even with identical content.
  if (!row || row.userId !== userId || row.id !== artifactId) throw notFound('Artifact not found.');
  assertImmutableAccountKey(row.objectKey);
  const expectedKey = `accounts/${userId}/revisions/${row.revisionId}/artifacts/${row.digest}.bundle`;
  if (row.objectKey !== expectedKey) throw new AppError(500, 'INTERNAL', 'Stored artifact key is invalid.', null);
  // Count signing latency against the absolute expiration rather than extending the signed lifetime.
  const expiresAt = new Date(dependencies.now().getTime() + GET_URL_TTL_SECONDS * 1000).toISOString();
  let url: string;
  try { url = await dependencies.sign(row.objectKey, GET_URL_TTL_SECONDS); }
  catch { throw new AppError(500, 'INTERNAL', 'Could not sign a download.', null); }
  return artifactDownloadTicketSchema.parse({ artifactId: row.id, revisionId: row.revisionId, url, digest: row.digest, expiresAt });
}
