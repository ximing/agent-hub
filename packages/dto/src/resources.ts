import { z } from 'zod';
import {
  assetContentSchema,
  contentKindRaw,
  knownSelectorAgrees,
  requiredSemanticsRequestSchema,
  requiredSemanticsSchema,
  type AssetContent,
} from './content.js';
import {
  agentProductResponseSchema,
  agentProductSchema,
  assetKindResponseSchema,
  assetStorageModeResponseSchema,
  bindingScopeResponseSchema,
  bindingScopeSchema,
  classifyPreserved,
  evidenceKindResponseSchema,
  jobStatusResponseSchema,
  jobTypeResponseSchema,
  revisionSelectorKindResponseSchema,
  revisionSelectorKindSchema,
  supportStatusResponseSchema,
  uploadSessionStateResponseSchema,
} from './enums.js';
import { relativeLogicalPathSchema } from './paths.js';
import {
  fail,
  generationSchema,
  idSchema,
  isoDateTimeSchema,
  jsonValueSchema,
  pageSchema,
  safeIntegerSchema,
  sha256HexSchema,
} from './primitives.js';

const sourceSchema = z.object({
  name: z.string().min(1),
  externalId: z.string().nullable(),
});

export const accountSchema = z.object({
  id: idSchema,
  displayName: z.string().nullable(),
  createdAt: isoDateTimeSchema,
});
export type Account = z.infer<typeof accountSchema>;

export const deviceSchema = z.object({
  id: idSchema,
  userId: idSchema,
  name: z.string().min(1),
  credentialId: idSchema.nullable(),
  lastSeenAt: isoDateTimeSchema.nullable(),
  createdAt: isoDateTimeSchema,
});
export type Device = z.infer<typeof deviceSchema>;

export const meSchema = z.object({
  account: accountSchema,
  devices: z.array(deviceSchema),
});
export type Me = z.infer<typeof meSchema>;

export const accessTokenSchema = z.object({
  id: idSchema,
  userId: idSchema,
  deviceId: idSchema.nullable(),
  preview: z.string().min(4),
  createdAt: isoDateTimeSchema,
  revokedAt: isoDateTimeSchema.nullable(),
});
export type AccessToken = z.infer<typeof accessTokenSchema>;

export const issueAccessTokenRequestSchema = z
  .object({
    deviceId: idSchema.nullable(),
    label: z.string().min(1).max(200),
  })
  .strict();
export type IssueAccessTokenRequest = z.infer<typeof issueAccessTokenRequestSchema>;

export const issueAccessTokenResponseSchema = z.object({
  accessToken: accessTokenSchema,
  token: z.string().min(16),
});
export type IssueAccessTokenResponse = z.infer<typeof issueAccessTokenResponseSchema>;

export const revokeAccessTokenResponseSchema = z.object({
  id: idSchema,
  revokedAt: isoDateTimeSchema,
});
export type RevokeAccessTokenResponse = z.infer<typeof revokeAccessTokenResponseSchema>;

export const externalReferenceSchema = z.object({
  pluginId: z.string().regex(/^[a-z0-9]+(?:-[a-z0-9]+)*$/).max(100),
  externalId: z.string().min(1).max(256),
  externalName: z.string().min(1).max(256),
  upstreamVersion: z.string().min(1).max(128).nullable(),
  expectedDigest: sha256HexSchema.nullable(),
  locatorHints: z.record(z.string().min(1).max(64), z.string().max(256)),
});
export type ExternalReference = z.infer<typeof externalReferenceSchema>;
export const externalReferenceRequestSchema = externalReferenceSchema.strict();

export const assetSchema = z.object({
  id: idSchema,
  kind: assetKindResponseSchema,
  storageMode: assetStorageModeResponseSchema,
  externalReference: externalReferenceSchema.nullable(),
  slug: z.string().regex(/^[a-z0-9]+(?:-[a-z0-9]+)*$/),
  title: z.string().min(1),
  description: z.string().nullable(),
  tags: z.array(z.string().min(1)),
  favorite: z.boolean(),
  headRevisionId: idSchema.nullable(),
  source: sourceSchema.nullable(),
  createdAt: isoDateTimeSchema,
  updatedAt: isoDateTimeSchema,
}).superRefine((value, ctx) => {
  if (value.storageMode === 'hosted' && value.externalReference !== null) {
    fail(ctx, 'hosted assets cannot have an external reference', ['externalReference']);
  }
  if (value.storageMode === 'externalReference') {
    if (value.externalReference === null) fail(ctx, 'external reference is required', ['externalReference']);
    if (value.kind !== 'skill') fail(ctx, 'external references must be skills', ['kind']);
    if (value.headRevisionId !== null) fail(ctx, 'external references cannot have a revision', ['headRevisionId']);
  }
});
export type Asset = z.infer<typeof assetSchema>;

export const assetPageSchema = pageSchema(assetSchema);
export type AssetPage = z.infer<typeof assetPageSchema>;

export const manifestEntrySchema = z.object({
  relativePath: relativeLogicalPathSchema,
  byteLength: safeIntegerSchema,
  digest: sha256HexSchema,
  mediaType: z.string().min(1),
  executable: z.boolean(),
});

export const revisionSchema = z
  .object({
    id: idSchema,
    assetId: idSchema,
    kind: assetKindResponseSchema,
    baseRevisionId: idSchema.nullable(),
    contentDigest: sha256HexSchema,
    sourceObjectKey: z.string().nullable(),
    manifest: z.array(manifestEntrySchema),
    content: assetContentSchema,
    createdAt: isoDateTimeSchema,
  })
  .superRefine((value, ctx) => {
    if (value.kind !== contentKindRaw(value.content as AssetContent)) {
      fail(ctx, 'revision kind does not match content kind', ['kind']);
    }
  });
export type Revision = z.infer<typeof revisionSchema>;

export const uploadSessionSchema = z.object({
  id: idSchema,
  userId: idSchema,
  state: uploadSessionStateResponseSchema,
  baseRevisionId: idSchema.nullable(),
  contentDigest: sha256HexSchema,
  byteLength: safeIntegerSchema,
  fileCount: safeIntegerSchema,
  expiresAt: isoDateTimeSchema,
  createdAt: isoDateTimeSchema,
});
export type UploadSession = z.infer<typeof uploadSessionSchema>;

export const projectSchema = z.object({
  id: idSchema,
  name: z.string().min(1),
  repositoryHint: z.string().nullable(),
  createdAt: isoDateTimeSchema,
  updatedAt: isoDateTimeSchema,
});
export type Project = z.infer<typeof projectSchema>;

export const projectPageSchema = pageSchema(projectSchema);
export type ProjectPage = z.infer<typeof projectPageSchema>;

export const deviceProjectSchema = z.object({
  id: idSchema,
  deviceId: idSchema,
  projectId: idSchema,
  localInstanceId: idSchema,
  generation: generationSchema,
  createdAt: isoDateTimeSchema,
  updatedAt: isoDateTimeSchema,
});
export type DeviceProject = z.infer<typeof deviceProjectSchema>;

const bindingTargetRequestSchema = z
  .object({
    product: agentProductSchema,
    surface: bindingScopeSchema,
    nativeEntry: z.string().min(1),
  })
  .strict();

const bindingTargetSchema = z.object({
  product: agentProductResponseSchema,
  surface: bindingScopeResponseSchema,
  nativeEntry: z.string().min(1),
});

function refineRevisionSelector(
  value: { kind: string; revisionId: string | null },
  ctx: z.RefinementCtx,
): void {
  const classified = classifyPreserved(value.kind, ['pinned', 'followLatest'] as const);
  if ('unknown' in classified) return;
  if (classified.known === 'pinned' && value.revisionId === null) {
    fail(ctx, 'pinned selector requires revisionId', ['revisionId']);
  }
  if (classified.known === 'followLatest' && value.revisionId !== null) {
    fail(ctx, 'followLatest selector requires a null revisionId', ['revisionId']);
  }
}

const revisionSelectorShape = {
  kind: revisionSelectorKindSchema,
  revisionId: idSchema.nullable(),
};

export const revisionSelectorRequestSchema = z.object(revisionSelectorShape).strict().superRefine(refineRevisionSelector);
export type RevisionSelectorRequest = z.infer<typeof revisionSelectorRequestSchema>;

export const revisionSelectorSchema = z
  .object({
    kind: revisionSelectorKindResponseSchema,
    revisionId: idSchema.nullable(),
  })
  .superRefine(refineRevisionSelector);
export type RevisionSelector = z.infer<typeof revisionSelectorSchema>;

function bindingShape(strict: boolean) {
  return {
    assetId: idSchema,
    scope: strict ? bindingScopeSchema : bindingScopeResponseSchema,
    projectId: idSchema.nullable(),
    targets: z.array(strict ? bindingTargetRequestSchema : bindingTargetSchema).min(1),
    revisionSelector: strict ? revisionSelectorRequestSchema : revisionSelectorSchema,
    enabled: z.boolean(),
    generation: generationSchema,
    requiredSemantics: (strict ? requiredSemanticsRequestSchema : requiredSemanticsSchema).nullable(),
  };
}

function refineBinding(value: { scope: string; projectId: string | null }, ctx: z.RefinementCtx): void {
  const issue = knownSelectorAgrees(value.scope, value.projectId);
  if (issue) fail(ctx, issue, ['projectId']);
}

export const bindingRequestSchema = z.object(bindingShape(true)).strict().superRefine(refineBinding);
export type BindingRequest = z.infer<typeof bindingRequestSchema>;

export const bindingSchema = z
  .object({
    id: idSchema,
    ...bindingShape(false),
    createdAt: isoDateTimeSchema,
    updatedAt: isoDateTimeSchema,
  })
  .superRefine(refineBinding);
export type Binding = z.infer<typeof bindingSchema>;

export const deviceSubscriptionSchema = z
  .object({
    id: idSchema,
    deviceId: idSchema,
    bindingId: idSchema,
    localInstanceIds: z.array(idSchema),
    enabled: z.boolean(),
    generation: generationSchema,
    tombstonedAt: isoDateTimeSchema.nullable(),
    updatedAt: isoDateTimeSchema,
  })
  .superRefine((value, ctx) => {
    if (value.tombstonedAt !== null && value.enabled) {
      fail(ctx, 'tombstoned subscription cannot stay enabled', ['enabled']);
    }
  });
export type DeviceSubscription = z.infer<typeof deviceSubscriptionSchema>;

const evidenceSchema = z.object({
  kind: evidenceKindResponseSchema,
  ref: z.string().nullable(),
  note: z.string().nullable(),
});

export const agentProfileSchema = z.object({
  id: idSchema,
  deviceId: idSchema,
  product: agentProductResponseSchema,
  surface: z.string().min(1),
  version: z.string().min(1),
  adapterVersion: z.string().min(1),
  generation: generationSchema,
  support: supportStatusResponseSchema,
  evidence: z.array(evidenceSchema),
  runtimeVerified: z.boolean(),
  capabilitiesDigest: sha256HexSchema.nullable(),
  createdAt: isoDateTimeSchema,
  updatedAt: isoDateTimeSchema,
});
export type AgentProfile = z.infer<typeof agentProfileSchema>;

export const artifactSchema = z.object({
  id: idSchema,
  revisionId: idSchema,
  adapterVersion: z.string().min(1),
  profileKey: z.string().min(1),
  digest: sha256HexSchema,
  objectKey: z.string().min(1),
  createdAt: isoDateTimeSchema,
});
export type Artifact = z.infer<typeof artifactSchema>;

export const jobSchema = z.object({
  id: idSchema,
  userId: idSchema,
  type: jobTypeResponseSchema,
  status: jobStatusResponseSchema,
  payload: z.record(z.string(), jsonValueSchema),
  attempts: safeIntegerSchema,
  runAt: isoDateTimeSchema,
  leaseId: idSchema.nullable(),
  lastError: z.string().nullable(),
  createdAt: isoDateTimeSchema,
  updatedAt: isoDateTimeSchema,
});
export type Job = z.infer<typeof jobSchema>;
