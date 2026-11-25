import { z } from 'zod';
import { agentProductSchema, assetKindSchema, bindingScopeSchema } from './enums.js';
import { cursorSchema, idSchema, isoDateTimeSchema, safeIntegerSchema } from './primitives.js';
import { assetSchema, bindingSchema, deviceSubscriptionSchema } from './resources.js';

const booleanQuery = z.enum(['true', 'false']).transform(value => value === 'true');
export const bindingListQuerySchema = z.object({
  scope: bindingScopeSchema.optional(),
  assetId: idSchema.optional(), projectId: idSchema.optional(),
  product: agentProductSchema.optional(), assetKind: assetKindSchema.optional(),
  q: z.string().trim().max(200).optional(),
  enabled: booleanQuery.optional(), includeDeleted: booleanQuery.default('false'),
  deviceId: idSchema.optional(), cursor: cursorSchema.optional(),
  limit: z.string().regex(/^[1-9][0-9]*$/).optional(), snapshotCursor: cursorSchema.optional(),
}).strict().superRefine((value, ctx) => {
  if (value.scope === 'user' && value.projectId !== undefined)
    ctx.addIssue({ code: 'custom', path: ['projectId'], message: 'user scope cannot include projectId' });
  if (value.cursor !== undefined && value.cursor !== '0' && value.snapshotCursor === undefined)
    ctx.addIssue({ code: 'custom', path: ['snapshotCursor'], message: 'subsequent pages require snapshotCursor' });
  if (value.cursor !== undefined && !Number.isSafeInteger(Number(value.cursor)))
    ctx.addIssue({ code: 'custom', path: ['cursor'], message: 'cursor is too large' });
  if (value.limit !== undefined && (!Number.isSafeInteger(Number(value.limit)) || Number(value.limit) > 100))
    ctx.addIssue({ code: 'custom', path: ['limit'], message: 'limit must be from 1 to 100' });
});
export type BindingListQuery = z.infer<typeof bindingListQuerySchema>;
export const bindingManagementItemSchema = z.object({
  binding: bindingSchema, tombstonedAt: isoDateTimeSchema.nullable(),
  resolvedRevisionId: idSchema.nullable(), asset: assetSchema.nullable(),
  subscription: deviceSubscriptionSchema.nullable(),
});
export type BindingManagementItem = z.infer<typeof bindingManagementItemSchema>;
export const bindingManagementPageSchema = z.object({
  items: z.array(bindingManagementItemSchema), nextCursor: cursorSchema.nullable(),
  total: safeIntegerSchema, deviceId: idSchema.nullable(), snapshotCursor: cursorSchema,
});
export type BindingManagementPage = z.infer<typeof bindingManagementPageSchema>;
