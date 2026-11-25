import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import {
  SUPPORT_STATUSES,
  canonicalOwnerSetDigest,
  classifyPreserved,
  contractSchemas,
  parseContract,
  type OwnerSetMember,
  assetSchema,
  externalReferenceRequestSchema,
  assetStorageModeSchema,
  assetStorageModeResponseSchema,
} from './index.js';

const fixturesDir = join(
  dirname(fileURLToPath((import.meta as { url: string }).url)),
  '../../../tests/fixtures/contract',
);

type Fixture = {
  name: string;
  schema: string;
  expect: 'accept' | 'reject';
  value: unknown;
};

function walk(dir: string): string[] {
  const files: string[] = [];
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) files.push(...walk(full));
    else if (entry.isFile() && entry.name.endsWith('.json')) files.push(full);
  }
  return files.sort();
}

function loadFixtures(): Fixture[] {
  return walk(fixturesDir).map((file) => {
    const parsed: unknown = JSON.parse(readFileSync(file, 'utf8'));
    if (typeof parsed !== 'object' || parsed === null) throw new Error(`fixture is not an object: ${file}`);
    const record = parsed as Record<string, unknown>;
    if (typeof record.name !== 'string' || typeof record.schema !== 'string') {
      throw new Error(`fixture is missing name or schema: ${file}`);
    }
    if (record.expect !== 'accept' && record.expect !== 'reject') {
      throw new Error(`fixture expect is invalid: ${file}`);
    }
    if (!Object.prototype.hasOwnProperty.call(record, 'value')) throw new Error(`fixture is missing value: ${file}`);
    return {
      name: record.name,
      schema: record.schema,
      expect: record.expect,
      value: record.value,
    };
  });
}

const fixtures = loadFixtures();

function fixtureNamed(name: string): Fixture {
  const found = fixtures.find((item) => item.name === name);
  if (!found) throw new Error(`missing fixture ${name}`);
  return found;
}

function accepted(name: string): unknown {
  const fixture = fixtureNamed(name);
  const result = parseContract(fixture.schema, fixture.value);
  if (!result.success) throw new Error(`${name} did not accept: ${JSON.stringify(result.error.issues)}`);
  return result.data;
}

describe('contract fixtures', () => {
  it('reads at least one shared fixture', () => {
    expect(fixtures.length).toBeGreaterThan(0);
  });

  for (const fixture of fixtures) {
    it(`${fixture.expect} ${fixture.schema} ${fixture.name}`, () => {
      const result = parseContract(fixture.schema, fixture.value);
      if (fixture.expect === 'accept') {
        expect(result.success ? 'ok' : result.error.issues).toBe('ok');
      } else {
        expect(result.success).toBe(false);
      }
    });
  }

  it('accepts every exported schema at least once', () => {
    const acceptedSchemas = new Set(fixtures.filter((item) => item.expect === 'accept').map((item) => item.schema));
    for (const name of Object.keys(contractSchemas)) {
      expect(acceptedSchemas.has(name), name).toBe(true);
    }
  });

  it('keeps parsed enums as strings when accept fixtures are serialized again', () => {
    for (const fixture of fixtures) {
      if (fixture.expect !== 'accept') continue;
      const result = parseContract(fixture.schema, fixture.value);
      if (!result.success) throw new Error(`${fixture.name} did not accept`);
      const encoded = JSON.stringify(result.data);
      if (encoded.includes('{"known":')) {
        throw new Error(`${fixture.name} re-serialized an enum wrapper: ${encoded}`);
      }
    }
  });
});

describe('response compatibility', () => {
  it('exposes reference metadata and preserves future storage modes only in responses', () => {
    const asset = assetSchema.parse(accepted('asset-external-reference'));
    expect(asset.storageMode).toBe('externalReference');
    expect(asset.externalReference?.pluginId).toBe('example-skills');
    expect(asset.headRevisionId).toBeNull();
    expect(assetStorageModeSchema.safeParse('future-storage').success).toBe(false);
    expect(assetStorageModeResponseSchema.parse('future-storage')).toBe('future-storage');
    expect(assetSchema.parse({ ...asset, storageMode: 'future-storage' }).storageMode).toBe('future-storage');
    expect(externalReferenceRequestSchema.safeParse({ ...asset.externalReference, body: 'extra content' }).success).toBe(false);
  });
  it('leaves unknown support as a string and classifies it without coercing', () => {
    const profile = accepted('agent-profile-experimental') as { support: string };
    expect(profile.support).toBe('experimental_support');
    const classified = classifyPreserved(profile.support, SUPPORT_STATUSES);
    expect(classified).toEqual({ unknown: 'experimental_support' });
    for (const known of SUPPORT_STATUSES) {
      expect(classified).not.toEqual({ known });
    }
  });

  it('classifies the documented support value unknown separately from an unrecognized string', () => {
    const profile = accepted('agent-profile-documented-unknown') as { support: string };
    expect(profile.support).toBe('unknown');
    expect(classifyPreserved(profile.support, SUPPORT_STATUSES)).toEqual({ known: 'unknown' });
    expect(classifyPreserved('unknown', ['native', 'unsupported'] as const)).toEqual({ unknown: 'unknown' });
  });

  it('strips unknown response keys', () => {
    const me = accepted('me-extra-key') as Record<string, unknown>;
    expect(me).not.toHaveProperty('unexpected');
    expect(me.account).toBeTypeOf('object');
  });

  it('does not keep a plaintext token on the stored access token', () => {
    const token = accepted('access-token-extra-plaintext') as Record<string, unknown>;
    expect(token).not.toHaveProperty('token');
    expect(token.revokedAt).toBeNull();
    const issued = accepted('issue-access-token-response') as { token?: string };
    expect(typeof issued.token).toBe('string');
  });
});

describe('canonicalOwnerSetDigest', () => {
  it('hashes sorted owner id, generation, revision, digest, and semantics', () => {
    const plan = fixtureNamed('deployment-plan').value as {
      ownerSet: OwnerSetMember[];
      ownerSetDigest: string;
    };
    expect(plan.ownerSet.length).toBeGreaterThan(1);
    expect(canonicalOwnerSetDigest(plan.ownerSet)).toBe(plan.ownerSetDigest);
    expect(canonicalOwnerSetDigest([...plan.ownerSet].reverse())).toBe(plan.ownerSetDigest);

    const idsOnly = createHash('sha256')
      .update([...plan.ownerSet].map((member) => member.ownerId).sort().join('\n'), 'utf8')
      .digest('hex');
    expect(plan.ownerSetDigest).not.toBe(idsOnly);

    const changed = plan.ownerSet.map((member, index) =>
      index === 0 ? { ...member, generation: member.generation === '1' ? '2' : '1' } : member,
    );
    expect(canonicalOwnerSetDigest(changed)).not.toBe(plan.ownerSetDigest);
    const changedSemantics = plan.ownerSet.map((member, index) =>
      index === 0 ? { ...member, semantics: `${member.semantics}:changed` } : member,
    );
    expect(canonicalOwnerSetDigest(changedSemantics)).not.toBe(plan.ownerSetDigest);
  });

  it('sorts unicode semantics by UTF-16 code units', () => {
    const plan = fixtureNamed('deployment-plan-utf16-owner-set').value as {
      ownerSet: OwnerSetMember[];
      ownerSetDigest: string;
    };
    expect(plan.ownerSet.map((member) => member.semantics)).toEqual(['\uFFFD', '😀', '\u00E9', 'e\u0301']);
    expect(canonicalOwnerSetDigest(plan.ownerSet)).toBe(plan.ownerSetDigest);
    expect(canonicalOwnerSetDigest([...plan.ownerSet].reverse())).toBe(plan.ownerSetDigest);
  });
});
