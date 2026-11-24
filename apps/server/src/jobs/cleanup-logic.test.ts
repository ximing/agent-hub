import { describe, expect, it } from 'vitest';
import { deletableStagingKey, shouldExpireOpenUpload } from './cleanup-logic.js';

const userId = '11111111-1111-4111-8111-111111111111';
const uploadId = '22222222-2222-4222-8222-222222222222';

describe('cleanup_objects decisions', () => {
  const now = new Date('2026-11-24T00:00:00.000Z');

  it('expires only open sessions at or after the deadline', () => {
    expect(shouldExpireOpenUpload('open', new Date('2026-11-23T23:59:59.000Z'), now)).toBe(true);
    expect(shouldExpireOpenUpload('open', now, now)).toBe(true);
    expect(shouldExpireOpenUpload('open', new Date('2026-11-24T00:00:01.000Z'), now)).toBe(false);
    for (const state of ['validating', 'published', 'failed', 'expired']) {
      expect(shouldExpireOpenUpload(state, new Date('2026-11-23T00:00:00.000Z'), now)).toBe(false);
    }
  });

  it('deletes the matching staging key and refuses published or mismatched keys', () => {
    const staging = `staging/${userId}/${uploadId}/source.bundle`;
    expect(deletableStagingKey(userId, uploadId, staging)).toBe(staging);
    expect(
      deletableStagingKey(userId, uploadId, `accounts/${userId}/revisions/${uploadId}/source.bundle`),
    ).toBeNull();
    expect(deletableStagingKey(userId, uploadId, `staging/${userId}/33333333-3333-4333-8333-333333333333/source.bundle`)).toBeNull();
    expect(deletableStagingKey('not-a-uuid', uploadId, staging)).toBeNull();
  });
});
