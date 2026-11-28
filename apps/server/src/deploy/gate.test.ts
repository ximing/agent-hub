import { describe, expect, it } from 'vitest';
import { AppError } from '../errors.js';
import { assertDeploymentExecutable } from './gate.js';

const products = ['claude', 'grok', 'codex', 'antigravity'] as const;

describe('assertDeploymentExecutable', () => {
  it('accepts the four skill profiles and rejects every other kind', () => {
    expect(() =>
      assertDeploymentExecutable(products.map((product) => ({ product, assetKind: 'skill' }))),
    ).not.toThrow();

    for (const product of products) {
      for (const assetKind of ['command', 'prompt', 'rule']) {
        expect(() => assertDeploymentExecutable([{ product, assetKind }])).toThrow(AppError);
      }
    }
    expect(() => assertDeploymentExecutable([{ product: 'catpaw', assetKind: 'skill' }])).not.toThrow();
    expect(() => assertDeploymentExecutable([{ product: 'catpaw', assetKind: 'command' }])).toThrow(AppError);
    expect(() => assertDeploymentExecutable([{ product: 'cline', assetKind: 'rule' }])).toThrow(AppError);
    expect(() => assertDeploymentExecutable([])).toThrow(AppError);
    try {
      assertDeploymentExecutable([
        { product: 'claude', assetKind: 'skill' },
        { product: 'claude', assetKind: 'command' },
      ]);
      throw new Error('mixed profile was accepted');
    } catch (error) {
      expect(error).toBeInstanceOf(AppError);
      expect((error as AppError).status).toBe(409);
      expect((error as AppError).code).toBe('PRECONDITION_FAILED');
    }
  });
});
