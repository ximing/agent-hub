import {
  commandContentRequestSchema,
  contentKindRaw,
  promptContentSchema,
  ruleContentRequestSchema,
  skillContentRequestSchema,
  type AssetContent,
  type AssetKind,
} from '@agent-hub/dto';
import { AppError } from '../errors.js';
import { validationError } from '../http/parse.js';

export function parseRevisionContent(kind: AssetKind, value: unknown): AssetContent {
  const parsed =
    kind === 'command'
      ? commandContentRequestSchema.safeParse(value)
      : kind === 'skill'
        ? skillContentRequestSchema.safeParse(value)
        : kind === 'prompt'
          ? promptContentSchema.safeParse(value)
          : ruleContentRequestSchema.safeParse(value);
  if (!parsed.success) throw validationError(parsed.error);
  if (hasUnknownKeys(value, parsed.data)) {
    throw new AppError(400, 'VALIDATION', 'Unknown content field.', [
      { path: ['content'], message: 'Unrecognized key' },
    ]);
  }
  if (contentKindRaw(parsed.data) !== kind) {
    throw new AppError(400, 'VALIDATION', 'Content kind does not match the asset.', null);
  }
  return parsed.data;
}

export function hasUnknownKeys(raw: unknown, parsed: unknown): boolean {
  if (Array.isArray(raw)) {
    if (!Array.isArray(parsed) || raw.length !== parsed.length) return true;
    return raw.some((item, index) => hasUnknownKeys(item, parsed[index]));
  }
  if (raw !== null && typeof raw === 'object') {
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) return true;
    const parsedRecord = parsed as Record<string, unknown>;
    const rawRecord = raw as Record<string, unknown>;
    for (const key of Object.keys(rawRecord)) {
      if (!Object.prototype.hasOwnProperty.call(parsedRecord, key)) return true;
      if (hasUnknownKeys(rawRecord[key], parsedRecord[key])) return true;
    }
  }
  return false;
}
