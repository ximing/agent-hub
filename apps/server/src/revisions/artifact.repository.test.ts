import { PgDialect } from 'drizzle-orm/pg-core';
import { describe, expect, it, vi } from 'vitest';
import { createExactArtifactDownload } from './artifact.service.js';

// Exercise the production predicate builder while replacing query execution and S3 signing.
// These are SQL-construction tests, not a PostgreSQL integration test.
const state = vi.hoisted(() => ({ sql: '', params: [] as unknown[], limit: 0, sign: vi.fn(async (_key: string, _ttl: number) => 'https://objects.test/exact') }));
vi.mock('../db/index.js', () => ({ db: { select: () => ({ from: () => ({ where: (where: Parameters<PgDialect['sqlToQuery']>[0]) => ({
  limit: async (limit: number) => {
    const query = new PgDialect().sqlToQuery(where);
    state.sql = query.sql; state.params = query.params; state.limit = limit;
    return query.params[0] === USER && query.params[1] === OLD ? [row] : [];
  },
}) }) }) } }));
vi.mock('../storage/client.js', () => ({ presignGet: state.sign }));

const USER = '11111111-1111-4111-8111-111111111111';
const REVISION = '33333333-3333-4333-8333-333333333333';
const OLD = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const row = { id: OLD, userId: USER, revisionId: REVISION, digest: 'a'.repeat(64),
  objectKey: `accounts/${USER}/revisions/${REVISION}/artifacts/${'a'.repeat(64)}.bundle` };

describe('exact artifact production repository query', () => {
  it('constrains user_id and id rather than revision/latest and signs the stored immutable object', async () => {
    const ticket = await createExactArtifactDownload(USER, OLD);
    expect(ticket.artifactId).toBe(OLD);
    expect(state.sql).toBe('("artifacts"."user_id" = $1 and "artifacts"."id" = $2)');
    expect(state.params).toEqual([USER, OLD]);
    expect(state.limit).toBe(1);
    expect(state.sign).toHaveBeenCalledWith(row.objectKey, 300);
  });
  it('never signs another account artifact or a missing precise id', async () => {
    state.sign.mockClear();
    await expect(createExactArtifactDownload(REVISION, OLD)).rejects.toMatchObject({ code: 'NOT_FOUND' });
    await expect(createExactArtifactDownload(USER, REVISION)).rejects.toMatchObject({ code: 'NOT_FOUND' });
    expect(state.sign).not.toHaveBeenCalled();
  });
});
