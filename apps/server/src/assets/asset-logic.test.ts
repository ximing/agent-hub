import { describe, expect, it } from 'vitest';
import { ilikeContainsPattern } from './asset-logic.js';

describe('ilikeContainsPattern', () => {
  it('escapes wildcard characters', () => {
    expect(ilikeContainsPattern('100%_a\\b')).toBe('%100\\%\\_a\\\\b%');
  });
});
