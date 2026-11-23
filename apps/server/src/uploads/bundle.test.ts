import { describe, expect, it } from 'vitest';
import { encodeUstar, inspectBundle, sha256Bytes } from './bundle.js';

describe('bundle inspection', () => {
  it('accepts a regular file and rejects parent segments, absolute paths, and escaping symlinks', () => {
    const good = encodeUstar([{ path: 'notes/body.txt', kind: 'file', bytes: Buffer.from('hello') }]);
    expect(inspectBundle(good)).toEqual({ ok: true, fileCount: 1, unpackedBytes: 5 });
    expect(sha256Bytes(good)).toMatch(/^[0-9a-f]{64}$/);

    const parent = encodeUstar([{ path: '../evil.txt', kind: 'file', bytes: Buffer.from('x') }]);
    expect(inspectBundle(parent)).toEqual({ ok: false, reason: 'parent-segment' });

    const absolute = encodeUstar([{ path: '/tmp/evil.txt', kind: 'file', bytes: Buffer.from('x') }]);
    expect(inspectBundle(absolute)).toEqual({ ok: false, reason: 'absolute-path' });

    const link = encodeUstar([
      { path: 'notes/body.txt', kind: 'file', bytes: Buffer.from('hello') },
      { path: 'notes/escape', kind: 'symlink', target: '../outside' },
    ]);
    expect(inspectBundle(link)).toEqual({ ok: false, reason: 'parent-segment' });

    const absoluteLink = encodeUstar([
      { path: 'notes/body.txt', kind: 'file', bytes: Buffer.from('hello') },
      { path: 'notes/escape', kind: 'symlink', target: '/etc/passwd' },
    ]);
    expect(inspectBundle(absoluteLink)).toEqual({ ok: false, reason: 'absolute-path' });

    const inside = encodeUstar([
      { path: 'notes/body.txt', kind: 'file', bytes: Buffer.from('hello') },
      { path: 'alias.txt', kind: 'symlink', target: 'notes/body.txt' },
    ]);
    expect(inspectBundle(inside)).toEqual({ ok: true, fileCount: 1, unpackedBytes: 5 });

    const collision = encodeUstar([
      { path: 'Body.txt', kind: 'file', bytes: Buffer.from('a') },
      { path: 'body.txt', kind: 'file', bytes: Buffer.from('b') },
    ]);
    expect(inspectBundle(collision)).toEqual({ ok: false, reason: 'case-collision' });
  });
});
