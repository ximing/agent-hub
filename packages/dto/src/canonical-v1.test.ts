import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { canonicalOwnerSetDigest, canonicalOwnerSetDocument, type OwnerSetMember } from './owner-set.js';

type TreeEntry = { path: string; text: string };
type CanonicalFixtures = {
  ownerSetCases: { name: string; members: OwnerSetMember[]; document: string; digest: string }[];
  artifactTreeCases: { name: string; entries: TreeEntry[]; paths: string[]; document: string; digest: string }[];
};

// Function vectors are JSON in a .fixture file, separate from the .json wire-schema corpus.
const fixturePath = join(
  dirname(fileURLToPath((import.meta as { url: string }).url)),
  '../../../tests/fixtures/contract/canonical-v1.fixture',
);
const fixtures = JSON.parse(readFileSync(fixturePath, 'utf8')) as CanonicalFixtures;
const sha256 = (text: string): string => createHash('sha256').update(text, 'utf8').digest('hex');

describe('canonical V1 cross-language function vectors', () => {
  for (const vector of fixtures.ownerSetCases) {
    it(`owner-set ${vector.name}`, () => {
      expect(canonicalOwnerSetDocument(vector.members)).toBe(vector.document);
      expect(canonicalOwnerSetDigest(vector.members)).toBe(vector.digest);
      expect(canonicalOwnerSetDigest([...vector.members].reverse())).toBe(vector.digest);
    });
  }

  for (const vector of fixtures.artifactTreeCases) {
    it(`artifact tree ${vector.name}`, () => {
      // Pure reference from apps/server/src/jobs/compile-artifact.ts treeDigest.
      // Avoid importing that module: its service/database imports are unrelated to canonical bytes.
      const files = Object.fromEntries(vector.entries.map(({ path, text }) => [path, text]));
      const paths = Object.keys(files).sort();
      const document = paths.map((path) => `${path} ${sha256(files[path] ?? '')}`).join('\n');
      expect(paths).toEqual(vector.paths);
      expect(paths.length).toBe(vector.entries.length);
      expect(document).toBe(vector.document);
      expect(sha256(document)).toBe(vector.digest);
    });
  }

  it('sorts complete escaped owner rows rather than raw owner IDs', () => {
    const vector = fixtures.ownerSetCases.find(({ name }) => name === 'encoded-line-order');
    expect(vector).toBeDefined();
    const rawOwnerOrder = [...vector!.members].sort((left, right) =>
      left.ownerId < right.ownerId ? -1 : left.ownerId > right.ownerId ? 1 : 0,
    );
    const rowsInRawOrder = rawOwnerOrder.map((member) => canonicalOwnerSetDocument([member])).join('\n');
    expect(rowsInRawOrder).not.toBe(vector!.document);
  });

  it('sorts tree paths before rendering digest lines', () => {
    const vector = fixtures.artifactTreeCases.find(({ name }) => name === 'path-before-rendered-line');
    expect(vector).toBeDefined();
    const sortedLines = vector!.entries.map(({ path, text }) => `${path} ${sha256(text)}`).sort().join('\n');
    expect(sortedLines).not.toBe(vector!.document);
  });

  it('retains both composed and decomposed raw paths in the server reference', () => {
    const vector = fixtures.artifactTreeCases.find(({ name }) => name === 'unicode-raw-paths');
    expect(vector).toBeDefined();
    expect(vector!.paths).toContain('\u00E9.txt');
    expect(vector!.paths).toContain('e\u0301.txt');
    expect(vector!.paths.length).toBe(4);
    expect('\u00E9.txt').not.toBe('e\u0301.txt');
  });
});
