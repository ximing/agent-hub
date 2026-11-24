import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { artifactDownloadTicketSchema, parseContract } from './index.js';

const fixture = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), 'artifact-download.fixture'), 'utf8')) as {
  ticket: Record<string, string>;
  payloads: { name: string; rawJSON: string; digest: string; wireDigest: string }[];
};
const hash = (text: string) => createHash('sha256').update(text).digest('hex');

describe('exact artifact ticket cross-language contract', () => {
  it('accepts the shared five-field ticket', () => {
    expect(artifactDownloadTicketSchema.parse(fixture.ticket)).toEqual(fixture.ticket);
    expect(parseContract('ArtifactDownloadTicket', fixture.ticket).success).toBe(true);
  });
  it.each(Object.keys(fixture.ticket))('requires non-null %s', (field) => {
    const missing = { ...fixture.ticket };
    delete missing[field];
    expect(artifactDownloadTicketSchema.safeParse(missing).success).toBe(false);
    expect(artifactDownloadTicketSchema.safeParse({ ...fixture.ticket, [field]: null }).success).toBe(false);
  });
  it.each([
    ['artifactId', 'revision-latest'], ['revisionId', 'head'], ['digest', 'A'.repeat(64)],
    ['expiresAt', '2030-02-30T00:00:00Z'], ['url', 'file:///tmp/a'],
    ['url', 'https://user:password@objects.test/a'], ['url', 'https://objects.test/a#fragment'],
  ])('rejects invalid %s=%s', (field, value) => {
    expect(artifactDownloadTicketSchema.safeParse({ ...fixture.ticket, [field]: value }).success).toBe(false);
  });
  it('rejects unknown fields', () => {
    expect(artifactDownloadTicketSchema.safeParse({ ...fixture.ticket, latest: true }).success).toBe(false);
  });
  it.each(fixture.payloads)('$name hashes decoded content, not raw JSON', ({ rawJSON, digest, wireDigest }) => {
    const envelope = JSON.parse(rawJSON) as { layout: string; text: string; files: Record<string, string> };
    const contentDigest = envelope.layout === 'file' ? hash(envelope.text) : hash(Object.keys(envelope.files).sort()
      .map((path) => `${path} ${hash(envelope.files[path]!)}`).join('\n'));
    expect(contentDigest).toBe(digest);
    expect(hash(rawJSON)).toBe(wireDigest);
    expect(wireDigest).not.toBe(digest);
  });
});
