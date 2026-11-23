import { describe, expect, it } from 'vitest';
import { AppError } from '../errors.js';
import { parseRevisionContent } from './content.js';

const prompt = {
  kind: 'prompt',
  description: null,
  body: 'Review {{topic}}',
  variables: [{ name: 'topic', description: null, required: true }],
};

describe('parseRevisionContent', () => {
  it('rejects unknown prompt fields that the response schema would strip', () => {
    expect(() => parseRevisionContent('prompt', { ...prompt, extra: true })).toThrow(AppError);
    try {
      parseRevisionContent('prompt', {
        ...prompt,
        variables: [{ name: 'topic', description: null, required: true, extra: 1 }],
      });
      throw new Error('expected unknown nested key to fail');
    } catch (error) {
      expect(error).toBeInstanceOf(AppError);
      expect((error as AppError).code).toBe('VALIDATION');
      expect((error as AppError).status).toBe(400);
    }
  });

  it('rejects a command document posted as a prompt', () => {
    expect(() => parseRevisionContent('prompt', { ...prompt, kind: 'command' })).toThrow(AppError);
  });
});
