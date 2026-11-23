import { describe, expect, it } from 'vitest';
import { publicErrorText, retryDelayMs } from './queue-logic.js';

describe('queue logic', () => {
  it('backs off until the attempt limit and strips signed urls', () => {
    expect(retryDelayMs(1)).toBe(1_000);
    expect(retryDelayMs(4)).toBe(64_000);
    expect(retryDelayMs(5)).toBeNull();
    const text = publicErrorText(new Error('GetObject https://s3.example/bucket/key?X-Amz-Signature=abc failed'));
    expect(text).not.toMatch(/https?:\/\//);
    expect(text).not.toMatch(/X-Amz-Signature=/);
  });
});
