import { describe, expect, it } from 'vitest';
import { bindingDeleteGeneration } from './binding-list-logic.js';
describe('conditional binding deletion', () => {
  it('preserves legacy calls and arbitrary precision decimal generations', () => {
    expect(bindingDeleteGeneration(undefined)).toBeUndefined();
    expect(bindingDeleteGeneration('"90071992547409999"')).toBe('90071992547409999');
  });
  it('rejects weak, wildcard, multiple and unquoted generations', () => {
    for (const value of ['1','W/"1"','*','"01"','"1", "2"',['"1"','"2"']]) expect(() => bindingDeleteGeneration(value)).toThrow();
  });
});
