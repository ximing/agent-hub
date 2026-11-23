import { createHash, timingSafeEqual } from 'node:crypto';
import { MAX_FILE_BYTES, MAX_FILES, MAX_UNPACKED_BYTES } from './limits.js';

const BLOCK = 512;

export type BundleEntry = {
  path: string;
  kind: 'file' | 'symlink' | 'dir';
  bytes?: Uint8Array;
  target?: string;
};

export type BundleInspection =
  | { ok: true; fileCount: number; unpackedBytes: number }
  | { ok: false; reason: string };

type Member = {
  kind: 'file' | 'symlink' | 'dir';
  path: string;
  target: string;
};

export function sha256Bytes(bytes: Uint8Array): string {
  return createHash('sha256').update(bytes).digest('hex');
}

export function digestEquals(left: string, right: string): boolean {
  if (left.length !== right.length) return false;
  const a = Buffer.from(left);
  const b = Buffer.from(right);
  return a.length === b.length && timingSafeEqual(a, b);
}

export function encodeUstar(entries: readonly BundleEntry[]): Buffer {
  const blocks: Buffer[] = [];
  for (const entry of entries) {
    const header = Buffer.alloc(BLOCK);
    const pathBytes = Buffer.from(entry.path, 'utf8');
    if (pathBytes.length === 0 || pathBytes.length > 100) throw new Error('ustar name must fit in 100 bytes');
    pathBytes.copy(header, 0);
    writeOctal(header, 100, 8, entry.kind === 'dir' ? 0o755 : 0o644);
    writeOctal(header, 108, 8, 0);
    writeOctal(header, 116, 8, 0);
    const payload = entry.kind === 'file' ? Buffer.from(entry.bytes ?? new Uint8Array()) : Buffer.alloc(0);
    writeOctal(header, 124, 12, payload.length);
    writeOctal(header, 136, 12, 0);
    header.fill(0x20, 148, 156);
    header.write(entry.kind === 'dir' ? '5' : entry.kind === 'symlink' ? '2' : '0', 156, 'ascii');
    if (entry.target !== undefined) {
      const target = Buffer.from(entry.target, 'utf8');
      if (target.length > 100) throw new Error('ustar link name must fit in 100 bytes');
      target.copy(header, 157);
    }
    header.write('ustar', 257, 'ascii');
    header.write('00', 263, 'ascii');
    const octal = checksum(header).toString(8).padStart(6, '0');
    header.write(octal, 148, 'ascii');
    header[154] = 0;
    header[155] = 0x20;
    blocks.push(header);
    if (payload.length > 0) {
      const padded = Buffer.alloc(Math.ceil(payload.length / BLOCK) * BLOCK);
      payload.copy(padded);
      blocks.push(padded);
    }
  }
  blocks.push(Buffer.alloc(BLOCK), Buffer.alloc(BLOCK));
  return Buffer.concat(blocks);
}

export function inspectBundle(bytes: Uint8Array): BundleInspection {
  const buffer = Buffer.from(bytes);
  if (buffer.length < BLOCK || buffer.length % BLOCK !== 0) return { ok: false, reason: 'not-ustar' };
  const members: Member[] = [];
  const folded = new Set<string>();
  let unpackedBytes = 0;
  let offset = 0;
  let zeroBlocks = 0;
  while (offset + BLOCK <= buffer.length) {
    const header = buffer.subarray(offset, offset + BLOCK);
    offset += BLOCK;
    if (isZero(header)) {
      zeroBlocks += 1;
      if (zeroBlocks >= 2) break;
      continue;
    }
    if (zeroBlocks > 0) return { ok: false, reason: 'not-ustar' };
    if (!checksumMatches(header)) return { ok: false, reason: 'checksum' };
    if (header.subarray(257, 262).toString('ascii') !== 'ustar') return { ok: false, reason: 'not-ustar' };
    const type = header[156] === 0 ? '0' : String.fromCharCode(header[156] ?? 0);
    const size = readOctal(header, 124, 12);
    if (size === null || offset + paddedSize(size) > buffer.length) return { ok: false, reason: 'not-ustar' };
    offset += paddedSize(size);
    if (type === '1') return { ok: false, reason: 'hardlink' };
    if (type !== '0' && type !== '2' && type !== '5') return { ok: false, reason: 'special-file' };
    const normalized = normalizeRelative(type === '5' ? stripTrailingSlash(tarPath(header)) : tarPath(header));
    if ('reason' in normalized) return { ok: false, reason: normalized.reason };
    if (folded.has(normalized.path.toLowerCase())) return { ok: false, reason: 'case-collision' };
    folded.add(normalized.path.toLowerCase());
    if (type === '0') {
      if (size > MAX_FILE_BYTES) return { ok: false, reason: 'unpack-limit' };
      unpackedBytes += size;
      if (unpackedBytes > MAX_UNPACKED_BYTES) return { ok: false, reason: 'unpack-limit' };
    }
    members.push({
      kind: type === '5' ? 'dir' : type === '2' ? 'symlink' : 'file',
      path: normalized.path,
      target: cString(header, 157, 100),
    });
    if (members.length > MAX_FILES) return { ok: false, reason: 'unpack-limit' };
  }
  if (zeroBlocks < 1) return { ok: false, reason: 'not-ustar' };
  const files = new Set(members.filter((member) => member.kind === 'file').map((member) => member.path));
  if (files.size === 0 || files.size > MAX_FILES) return { ok: false, reason: 'unpack-limit' };
  for (const member of members) {
    if (member.kind !== 'symlink') continue;
    const resolved = resolveLink(member.path, member.target);
    if ('reason' in resolved) return { ok: false, reason: resolved.reason };
    if (!files.has(resolved.path)) return { ok: false, reason: 'symlink-escape' };
  }
  return { ok: true, fileCount: files.size, unpackedBytes };
}

function resolveLink(fromPath: string, target: string): { path: string } | { reason: string } {
  if (target.startsWith('/') || /^[A-Za-z]:/.test(target)) return { reason: 'absolute-path' };
  if (target.split('/').includes('..')) return { reason: 'parent-segment' };
  const stack = fromPath.split('/').slice(0, -1);
  for (const part of target.split('/')) {
    if (part === '' || part === '.') continue;
    if (part === '..' || part.includes('\0') || part.includes('\\')) return { reason: 'parent-segment' };
    stack.push(part);
  }
  if (stack.length === 0) return { reason: 'symlink-escape' };
  return { path: stack.join('/') };
}

function normalizeRelative(value: string): { path: string } | { reason: string } {
  if (value.length === 0) return { reason: 'parent-segment' };
  if (value.startsWith('/') || /^[A-Za-z]:/.test(value)) return { reason: 'absolute-path' };
  const parts: string[] = [];
  for (const part of value.split('/')) {
    if (part === '' || part === '.') continue;
    if (part === '..') return { reason: 'parent-segment' };
    if (part.includes('\0') || part.includes('\\')) return { reason: 'parent-segment' };
    parts.push(part);
  }
  if (parts.length === 0) return { reason: 'parent-segment' };
  return { path: parts.join('/') };
}

function stripTrailingSlash(value: string): string {
  return value.endsWith('/') ? value.slice(0, -1) : value;
}

function tarPath(header: Buffer): string {
  const name = cString(header, 0, 100);
  const prefix = cString(header, 345, 155);
  return prefix.length === 0 ? name : `${prefix}/${name}`;
}

function cString(buffer: Buffer, start: number, length: number): string {
  const slice = buffer.subarray(start, start + length);
  const nul = slice.indexOf(0);
  return slice.subarray(0, nul === -1 ? slice.length : nul).toString('utf8');
}

function readOctal(buffer: Buffer, offset: number, length: number): number | null {
  const raw = buffer.subarray(offset, offset + length).toString('utf8').split('\0')[0]?.trim() ?? '';
  if (!/^[0-7]+$/.test(raw)) return null;
  const value = Number.parseInt(raw, 8);
  return Number.isSafeInteger(value) ? value : null;
}

function writeOctal(header: Buffer, offset: number, length: number, value: number): void {
  const text = value.toString(8).padStart(length - 1, '0');
  header.write(text, offset, 'ascii');
  header[offset + length - 1] = 0;
}

function checksum(header: Buffer): number {
  let sum = 0;
  for (let index = 0; index < BLOCK; index += 1) sum += header[index] ?? 0;
  return sum;
}

function checksumMatches(header: Buffer): boolean {
  const stored = readOctal(header, 148, 8);
  if (stored === null) return false;
  let sum = 0;
  for (let index = 0; index < BLOCK; index += 1) {
    sum += index >= 148 && index < 156 ? 32 : (header[index] ?? 0);
  }
  return sum === stored;
}

function paddedSize(size: number): number {
  if (size <= 0) return 0;
  return Math.ceil(size / BLOCK) * BLOCK;
}

function isZero(header: Buffer): boolean {
  for (const byte of header) if (byte !== 0) return false;
  return true;
}
