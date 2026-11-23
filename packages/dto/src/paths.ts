import { z } from 'zod';
import { logicalRootResponseSchema, logicalRootSchema } from './enums.js';
import { fail } from './primitives.js';

const CODEX_SLOT_ROOTS: ReadonlySet<string> = new Set(['codexUserPresetSlot', 'codexProjectPresetSlot']);

export function relativeLogicalPathIssue(value: string): string | null {
  if (value.length === 0) return 'logical relative path is empty';
  if (value.includes('\0')) return 'logical relative path contains a null byte';
  if (value.includes('\\')) return 'logical relative path contains a backslash';
  if (value.startsWith('/')) return 'logical relative path is absolute';
  if (/^[A-Za-z]:/.test(value)) return 'logical relative path is absolute';
  const segments = value.split('/');
  for (const segment of segments) {
    if (segment.length === 0) return 'logical relative path contains an empty segment';
    if (segment === '..') return 'logical relative path contains a parent segment';
  }
  return null;
}

export function logicalPathIssue(rootRaw: string, relativePath: string): string | null {
  const relative = relativeLogicalPathIssue(relativePath);
  if (relative) return relative;
  if (CODEX_SLOT_ROOTS.has(rootRaw) && !/^[0-9]$/.test(relativePath)) {
    return 'Codex preset slot path must be a single digit 0-9';
  }
  return null;
}

export function targetGroupIdIssue(value: string): string | null {
  if (value.length === 0 || value.length > 200) return 'invalid targetGroupId';
  if (value.includes('\0') || value.includes('/') || value.includes('\\') || value.includes('..')) {
    return 'targetGroupId must not contain a path';
  }
  return null;
}

function logicalPathObject<T extends z.ZodTypeAny>(root: T, strict: boolean) {
  const object = z.object({
    root,
    relativePath: z.string(),
  });
  const base = strict ? object.strict() : object;
  return base.superRefine((value, ctx) => {
    const rootRaw = typeof value.root === 'string' ? value.root : '';
    const issue = logicalPathIssue(rootRaw, value.relativePath);
    if (issue) fail(ctx, issue, ['relativePath']);
  });
}

export const logicalPathRequestSchema = logicalPathObject(logicalRootSchema, true);
export const logicalPathSchema = logicalPathObject(logicalRootResponseSchema, false);
export type LogicalPath = z.infer<typeof logicalPathSchema>;
export type LogicalPathRequest = z.infer<typeof logicalPathRequestSchema>;

export const relativeLogicalPathSchema = z.string().superRefine((value, ctx) => {
  const issue = relativeLogicalPathIssue(value);
  if (issue) fail(ctx, issue);
});
