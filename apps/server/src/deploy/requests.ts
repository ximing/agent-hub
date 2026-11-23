import {
  agentProductSchema,
  bindingRequestSchema,
  bindingScopeSchema,
  cursorSchema,
  evidenceKindSchema,
  expectedExistingStateSchema,
  generationSchema,
  idSchema,
  logicalPathRequestSchema,
  requiredSemanticsRequestSchema,
  revisionSelectorRequestSchema,
  sha256HexSchema,
  supportStatusSchema,
} from '@agent-hub/dto';
import { z } from 'zod';

export const createProjectRequestSchema = z
  .object({
    name: z.string().min(1).max(200),
    repositoryHint: z.string().max(500).nullable(),
  })
  .strict();

export const putDeviceProjectRequestSchema = z
  .object({
    deviceId: idSchema,
    projectId: idSchema,
    localInstanceId: idSchema,
    baseGeneration: generationSchema,
  })
  .strict();

export const bindingTargetRequestSchema = z
  .object({
    product: agentProductSchema,
    surface: bindingScopeSchema,
    nativeEntry: z.string().min(1).max(200),
  })
  .strict();

export const patchBindingRequestSchema = z
  .object({
    baseGeneration: generationSchema,
    scope: bindingScopeSchema.optional(),
    projectId: idSchema.nullable().optional(),
    targets: z.array(bindingTargetRequestSchema).min(1).optional(),
    revisionSelector: revisionSelectorRequestSchema.optional(),
    enabled: z.boolean().optional(),
    requiredSemantics: requiredSemanticsRequestSchema.nullable().optional(),
  })
  .strict()
  .refine((value) => Object.keys(value).some((key) => key !== 'baseGeneration'), {
    message: 'At least one field is required.',
  });

export const putSubscriptionRequestSchema = z
  .object({
    baseGeneration: generationSchema,
    localInstanceIds: z.array(idSchema).max(20),
    enabled: z.boolean(),
    tombstone: z.boolean(),
  })
  .strict()
  .superRefine((value, ctx) => {
    if (value.tombstone && value.enabled) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, message: 'tombstoned subscription cannot stay enabled', path: ['enabled'] });
    }
  });

const evidenceRequestSchema = z
  .object({
    kind: evidenceKindSchema,
    ref: z.string().nullable(),
    note: z.string().nullable(),
  })
  .strict();

export const putAgentProfileRequestSchema = z
  .object({
    baseGeneration: generationSchema,
    product: agentProductSchema,
    surface: z.string().min(1).max(100),
    version: z.string().min(1).max(100),
    adapterVersion: z.string().min(1).max(100),
    support: supportStatusSchema,
    evidence: z.array(evidenceRequestSchema).max(20),
    runtimeVerified: z.boolean(),
    capabilitiesDigest: sha256HexSchema.nullable(),
  })
  .strict();

export const createDeploymentPlanRequestSchema = z
  .object({
    deviceId: idSchema,
    localInstanceId: idSchema,
    targetGroupId: z.string().min(1).max(200),
    logicalPath: logicalPathRequestSchema,
    expectedExistingState: expectedExistingStateSchema,
    localMappingGeneration: generationSchema,
    rootIdentityDigest: sha256HexSchema,
    discoveredReaders: z.array(z.string().min(1).max(64)).max(16),
  })
  .strict();

export const syncQuerySchema = z.object({ since: cursorSchema }).strict();

export { bindingRequestSchema };
