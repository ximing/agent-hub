import { describe, it, expect } from 'vitest';
import { bindingListQuerySchema } from './index.js';

describe('binding management queries', () => {
  it('accepts precise boolean values and literal search text', () => {
    expect(bindingListQuerySchema.parse({ enabled: 'false', q: '  %_中文  ' })).toMatchObject({ enabled: false, includeDeleted: false, q: '%_中文' });
    expect(bindingListQuerySchema.safeParse({ enabled: '0' }).success).toBe(false);
  });
  it('rejects mismatched scope, unsafe paging and missing snapshots', () => {
    for (const value of [{ scope: 'user', projectId: '11111111-1111-4111-8111-111111111111' }, {cursor:'1'}, {limit:'101'}, {limit:'0'}, {cursor:'9007199254740992',snapshotCursor:'0'}, {q:'x'.repeat(201)}, {unknown:'x'}])
      expect(bindingListQuerySchema.safeParse(value).success).toBe(false);
    expect(bindingListQuerySchema.safeParse({ cursor:'50',snapshotCursor:'999999999999999999',limit:'100' }).success).toBe(true);
  });
});
