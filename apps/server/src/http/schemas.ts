import {
  accountSchema,
  assetKindSchema,
  assetStorageModeSchema,
  externalReferenceRequestSchema,
  assetSchema,
  cursorSchema,
  deviceSchema,
  idSchema,
  isoDateTimeSchema,
  issueAccessTokenRequestSchema,
  issueAccessTokenResponseSchema,
  sha256HexSchema,
  uploadSessionSchema,
} from '@agent-hub/dto';
import { z } from 'zod';
import { MAX_BUNDLE_BYTES } from '../uploads/limits.js';

const sourceRequestSchema = z
  .object({
    name: z.string().min(1).max(200),
    externalId: z.string().max(200).nullable(),
  })
  .strict();

const referenceRequestSchema = externalReferenceRequestSchema.superRefine((value, ctx) => {
  if (Object.keys(value.locatorHints).length > 16) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['locatorHints'], message: 'At most 16 locator hints are allowed.' });
  }
});
const assetFields = assetSchema.innerType().shape;

export const loginRequestSchema = z
  .object({
    displayName: z.string().trim().min(1).max(200),
    password: z.string().min(1).max(500),
  })
  .strict();
export type LoginRequest = z.infer<typeof loginRequestSchema>;

export const registerRequestSchema = z
  .object({
    displayName: z.string().trim().min(1).max(200),
    password: z.string().min(8).max(500),
  })
  .strict();

export const loginResponseSchema = z.object({
  account: accountSchema,
  token: issueAccessTokenResponseSchema.shape.token,
  expiresAt: isoDateTimeSchema,
});
export type LoginResponse = z.infer<typeof loginResponseSchema>;

export const oidcStatusSchema = z.object({ enabled: z.boolean() }).strict();

export const oidcExchangeRequestSchema = z
  .object({
    code: z.string().min(1).max(512),
  })
  .strict();

export const createDeviceRequestSchema = z
  .object({
    name: deviceSchema.shape.name.max(200),
  })
  .strict();

export const createAssetRequestSchema = z
  .object({
    kind: assetKindSchema,
    storageMode: assetStorageModeSchema.default('hosted'),
    externalReference: referenceRequestSchema.nullable().optional(),
    slug: assetFields.slug.max(200),
    title: assetFields.title.max(500),
    description: z.string().max(4000).nullable().optional(),
    tags: assetFields.tags.max(50).optional(),
    favorite: assetFields.favorite.optional(),
    source: sourceRequestSchema.nullable().optional(),
  })
  .strict()
  .superRefine((value, ctx) => {
    if (value.storageMode === 'externalReference' && (value.kind !== 'skill' || value.externalReference == null)) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['externalReference'], message: 'External references require a skill and reference metadata.' });
    }
    if (value.storageMode === 'hosted' && value.externalReference != null) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['externalReference'], message: 'Hosted assets cannot have reference metadata.' });
    }
  });
export type CreateAssetRequest = z.infer<typeof createAssetRequestSchema>;

export const updateAssetRequestSchema = z
  .object({
    slug: assetFields.slug.max(200).optional(),
    title: assetFields.title.max(500).optional(),
    description: z.string().max(4000).nullable().optional(),
    tags: assetFields.tags.max(50).optional(),
    favorite: assetFields.favorite.optional(),
    source: sourceRequestSchema.nullable().optional(),
    externalReference: externalReferenceRequestSchema.omit({ pluginId: true, externalId: true }).partial().strict()
      .superRefine((value, ctx) => {
        if (value.locatorHints && Object.keys(value.locatorHints).length > 16) {
          ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['locatorHints'], message: 'At most 16 locator hints are allowed.' });
        }
      }).optional(),
  })
  .strict()
  .refine((value) => Object.keys(value).length > 0, { message: 'At least one field is required.' });
export type UpdateAssetRequest = z.infer<typeof updateAssetRequestSchema>;

export const createRevisionRequestSchema = z
  .object({
    baseRevisionId: idSchema.nullable(),
    content: z.unknown(),
  })
  .strict();
export type CreateRevisionRequest = z.infer<typeof createRevisionRequestSchema>;

export const listAssetsQuerySchema = z
  .object({
    kind: assetKindSchema.optional(),
    storageMode: assetStorageModeSchema.optional(),
    q: z.string().min(1).max(200).optional(),
    tag: z.string().min(1).max(100).optional(),
    favorite: z.enum(['true', 'false']).optional(),
    cursor: cursorSchema.optional(),
    limit: z.string().regex(/^[1-9][0-9]*$/).optional(),
  })
  .strict();
export type ListAssetsQuery = z.infer<typeof listAssetsQuerySchema>;

export const pageQuerySchema = z
  .object({
    cursor: cursorSchema.optional(),
    limit: z.string().regex(/^[1-9][0-9]*$/).optional(),
  })
  .strict();
export type PageQuery = z.infer<typeof pageQuerySchema>;

export const idParamSchema = z.object({ id: idSchema }).strict();
export const assetRevisionParamSchema = z.object({ id: idSchema, revisionId: idSchema }).strict();

export const createUploadRequestSchema = z
  .object({
    assetId: idSchema,
    baseRevisionId: idSchema.nullable(),
    contentDigest: sha256HexSchema,
    byteLength: z.number().int().positive().max(MAX_BUNDLE_BYTES),
    fileCount: z.number().int().positive().max(200),
    content: z.unknown(),
  })
  .strict();
export type CreateUploadRequest = z.infer<typeof createUploadRequestSchema>;

export const createUploadResponseSchema = z.object({
  upload: uploadSessionSchema,
  put: z.object({
    method: z.literal('PUT'),
    url: z.string().url(),
    expiresAt: isoDateTimeSchema,
    contentType: z.literal('application/octet-stream'),
  }),
});

export const revisionDownloadResponseSchema = z.object({
  url: z.string().url(),
  expiresAt: isoDateTimeSchema,
});

export { issueAccessTokenRequestSchema };
