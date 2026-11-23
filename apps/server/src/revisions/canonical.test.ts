import { describe, expect, it } from 'vitest';
import { canonicalJson, sha256Hex } from './canonical.js';

describe('canonical JSON', () => {
  it('hashes key order independently and keeps Chinese text', () => {
    const left = canonicalJson({ b: 1, a: { d: '审查', c: true } });
    const right = canonicalJson({ a: { c: true, d: '审查' }, b: 1 });
    expect(left).toBe(right);
    expect(left).toContain('审查');
    expect(sha256Hex(left)).toMatch(/^[0-9a-f]{64}$/);
    expect(sha256Hex(canonicalJson({ a: '其他' }))).not.toBe(sha256Hex(left));
  });
});
