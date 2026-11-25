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
