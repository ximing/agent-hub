import { describe, expect, it } from 'vitest';
import { ACCESS_TOKEN_PREFIX, generateSecret, hashSecret, previewAccessToken, readBearerToken } from './token-logic.js';

describe('token logic', () => {
  it('stores a preview that is not the secret and hashes with sha256', () => {
    const token = generateSecret(ACCESS_TOKEN_PREFIX);
    const preview = previewAccessToken(token);
    expect(token.length).toBeGreaterThanOrEqual(16);
    expect(preview.length).toBeGreaterThanOrEqual(4);
    expect(preview).not.toBe(token);
    expect(token.startsWith(preview)).toBe(true);
    expect(token.slice(preview.length).length).toBeGreaterThan(8);
    expect(hashSecret(token)).toMatch(/^[0-9a-f]{64}$/);
    expect(readBearerToken(`Bearer ${token}`)).toBe(token);
    expect(readBearerToken('Basic abc')).toBeUndefined();
  });
});
