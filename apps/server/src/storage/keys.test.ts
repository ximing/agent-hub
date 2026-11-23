import { describe, expect, it } from 'vitest';
import { publishedObjectKey, stagingObjectKey } from './keys.js';

const userId = '11111111-1111-4111-8111-111111111111';
const uploadId = '22222222-2222-4222-8222-222222222222';
const revisionId = '33333333-3333-4333-8333-333333333333';

describe('object keys', () => {
  it('keeps staging and published prefixes apart', () => {
    expect(stagingObjectKey(userId, uploadId)).toBe(`staging/${userId}/${uploadId}/source.bundle`);
    expect(publishedObjectKey(userId, revisionId)).toBe(`accounts/${userId}/revisions/${revisionId}/source.bundle`);
    expect(() => stagingObjectKey('../etc', uploadId)).toThrow(/staging/);
    expect(() => publishedObjectKey(userId, '../secret')).toThrow(/revisions/);
  });
});
