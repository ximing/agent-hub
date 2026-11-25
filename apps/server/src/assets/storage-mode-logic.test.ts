import { describe, expect, it } from 'vitest';
import { assertHostedContent, assertServerInstallable } from './storage-mode-logic.js';
import { createAssetRequestSchema, updateAssetRequestSchema } from '../http/schemas.js';

const externalReference = {
  pluginId: 'example-skills', externalId: '1001', externalName: 'example-skill',
  upstreamVersion: null, expectedDigest: null, locatorHints: {},
};
const input = { kind: 'skill', slug: 'example-skill', title: 'Example skill', storageMode: 'externalReference', externalReference };

describe('external reference request boundaries', () => {
  it('defaults hosted storage and leaves description absent unless explicitly supplied', () => {
    expect(createAssetRequestSchema.parse({ kind: 'skill', slug: 'hosted', title: 'Hosted' }).storageMode).toBe('hosted');
    expect(createAssetRequestSchema.parse(input)).not.toHaveProperty('description');
    expect(createAssetRequestSchema.parse({ ...input, description: 'User note' }).description).toBe('User note');
  });

  it('rejects inconsistent storage modes and unknown reference content fields', () => {
    for (const patch of [
      { kind: 'prompt' }, { externalReference: null }, { storageMode: 'hosted' }, { storageMode: 'future-storage' },
      { externalReference: { ...externalReference, description: 'Upstream description' } },
      { externalReference: { ...externalReference, content: 'Skill content' } },
      { externalReference: { ...externalReference, pluginId: 'Invalid_ID' } },
    ]) expect(createAssetRequestSchema.safeParse({ ...input, ...patch }).success).toBe(false);
  });

  it('allows only mutable reference metadata on update and limits hints on both requests', () => {
    expect(updateAssetRequestSchema.parse({ externalReference: { upstreamVersion: '2', expectedDigest: null } })).toEqual({ externalReference: { upstreamVersion: '2', expectedDigest: null } });
    for (const patch of [
      { storageMode: 'hosted' }, { externalReference: null },
      { externalReference: { pluginId: 'other-skills' } }, { externalReference: { externalId: 'other' } },
      { externalReference: { body: 'content' } },
    ]) expect(updateAssetRequestSchema.safeParse(patch).success).toBe(false);
    const locatorHints = Object.fromEntries(Array.from({ length: 17 }, (_, i) => [`key${i}`, 'value']));
    expect(createAssetRequestSchema.safeParse({ ...input, externalReference: { ...externalReference, locatorHints } }).success).toBe(false);
    expect(updateAssetRequestSchema.safeParse({ externalReference: { locatorHints } }).success).toBe(false);
  });
});

describe('external reference guards', () => {
  it('rejects server content and installation with stable errors', () => {
    for (const [guard, code] of [
      [assertHostedContent, 'EXTERNAL_REFERENCE_NO_CONTENT'],
      [assertServerInstallable, 'EXTERNAL_REFERENCE_LOCAL_INSTALL_ONLY'],
    ] as const) {
      expect(() => guard({ storageMode: 'externalReference' })).toThrowError(expect.objectContaining({ status: 400, code }));
      expect(() => guard({ storageMode: 'hosted' })).not.toThrow();
    }
  });
});
