import { z } from 'zod';

/** Decimal string: "0" or a non-empty digit string without a leading zero. Rejects JSON numbers. */
export const decimalStringSchema = z.string().regex(/^(0|[1-9][0-9]*)$/);
export type DecimalString = z.infer<typeof decimalStringSchema>;

export const idSchema = z.string().uuid();
export type Id = z.infer<typeof idSchema>;

export const generationSchema = decimalStringSchema;
export type Generation = z.infer<typeof generationSchema>;

export const cursorSchema = decimalStringSchema;
export type Cursor = z.infer<typeof cursorSchema>;

const ISO_DATE_TIME =
  /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d+)?(Z|[+-]\d{2}:\d{2})$/;

export function isIsoDateTime(value: string): boolean {
  const match = ISO_DATE_TIME.exec(value);
  if (!match) return false;
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = Number(match[6]);
  const zone = match[8] ?? '';
  if (month < 1 || month > 12 || hour > 23 || minute > 59 || second > 60) return false;
  if (zone !== 'Z') {
    const zoneHour = Number(zone.slice(1, 3));
    const zoneMinute = Number(zone.slice(4, 6));
    if (zoneHour > 23 || zoneMinute > 59) return false;
  }
  const utc = new Date(Date.UTC(year, month - 1, day));
  return utc.getUTCFullYear() === year && utc.getUTCMonth() === month - 1 && utc.getUTCDate() === day;
}

export const isoDateTimeSchema = z.string().refine(isIsoDateTime, { message: 'expected ISO-8601 with timezone' });
export type IsoDateTime = z.infer<typeof isoDateTimeSchema>;

export const sha256HexSchema = z.string().regex(/^[0-9a-f]{64}$/);
export type Sha256Hex = z.infer<typeof sha256HexSchema>;

export type JsonValue =
  | null
  | string
  | number
  | boolean
  | JsonValue[]
  | { [key: string]: JsonValue };

export const jsonValueSchema: z.ZodType<JsonValue> = z.lazy(() =>
  z.union([
    z.null(),
    z.boolean(),
    z.number(),
    z.string(),
    z.array(jsonValueSchema),
    z.record(z.string(), jsonValueSchema),
  ]),
);

export const safeIntegerSchema = z.number().int().nonnegative().max(Number.MAX_SAFE_INTEGER);

export function fail(ctx: z.RefinementCtx, message: string, path: (string | number)[] = []): void {
  ctx.addIssue({ code: z.ZodIssueCode.custom, message, path });
}

export function pageSchema<T extends z.ZodTypeAny>(itemSchema: T) {
  return z.object({
    items: z.array(itemSchema),
    nextCursor: cursorSchema.nullable(),
  });
}

export type Page<T> = {
  items: T[];
  nextCursor: Cursor | null;
};
