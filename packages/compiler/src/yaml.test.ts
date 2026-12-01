import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { parseFrontmatterDocument } from './yaml.js';

const fixtures = JSON.parse(readFileSync(
  fileURLToPath(new URL('../../../tests/fixtures/skill-frontmatter/plain-scalars.json', import.meta.url).href), 'utf8',
)) as { accepted: string[]; rejected: string[] };

describe('Unicode plain frontmatter scalars', () => {
  it.each(fixtures.accepted)('preserves description bytes: %s', (description) => {
    const body = '\n# 渐进式展开\n';
    expect(parseFrontmatterDocument(`---\nname: progressive-disclosure\ndescription: ${description}\n---\n${body}`)).toEqual({
      ok: true,
      value: { values: { name: 'progressive-disclosure', description }, body },
    });
  });

  it.each(fixtures.rejected)('still rejects unsupported syntax and controls: %s', (description) => {
    expect(parseFrontmatterDocument(`---\nname: progressive-disclosure\ndescription: ${description}\n---\nBody\n`).ok).toBe(false);
  });
});

describe('Skill metadata', () => {
  it('reads string metadata without consuming following semantic fields', () => {
    expect(parseFrontmatterDocument('---\nname: csi\ndescription: Browser\nmetadata:\n  version: "0.9.0"\n  author: CSI\ndisable-model-invocation: true\n---\nBody\n')).toEqual({
      ok: true, value: { values: { name: 'csi', description: 'Browser', metadata: { version: '0.9.0', author: 'CSI' }, 'disable-model-invocation': true }, body: 'Body\n' },
    });
  });
  it.each([
    '  version: "0.9.0"\n  version: "1.0"',
    '  version: [unterminated',
    '  version: true',
    '   version: "0.9.0"',
    '  version: "unterminated',
    '  nested:\n    version: "0.9.0"',
  ])('rejects malformed or unsupported metadata: %s', (metadata) => {
    expect(parseFrontmatterDocument(`---\nname: csi\ndescription: Browser\nmetadata:\n${metadata}\n---\nBody\n`).ok).toBe(false);
  });
});
