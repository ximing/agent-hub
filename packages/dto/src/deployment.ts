import { z } from 'zod';
import { requiredSemanticsSchema } from './content.js';
import {
  deploymentPhaseResponseSchema,
  deploymentPhaseSchema,
  discoveryStateResponseSchema,
  EXISTING_NODE_KINDS,
  classifyPreserved,
  errorCodeResponseSchema,
  evidenceKindResponseSchema,
  existingNodeKindResponseSchema,
  localOperationKindResponseSchema,
  managementStateResponseSchema,
  runtimeStateResponseSchema,
  semanticExpressionResponseSchema,
  syncOpResponseSchema,
  syncResourceResponseSchema,
} from './enums.js';
import { canonicalOwnerSetDigest, ownerSetMemberSchema } from './owner-set.js';
import { logicalPathRequestSchema, logicalPathSchema, relativeLogicalPathIssue, targetGroupIdIssue } from './paths.js';
import { cursorSchema, fail, generationSchema, idSchema, isoDateTimeSchema, jsonValueSchema, sha256HexSchema } from './primitives.js';
import {
  agentProfileSchema,
  artifactSchema,
  bindingSchema,
  deviceProjectSchema,
  deviceSubscriptionSchema,
} from './resources.js';

const nodeIdentitySchema = z.object({
  device: generationSchema,
  inode: generationSchema,
});

const posixModeSchema = z.string().regex(/^0[0-7]{3}$/);

export const expectedExistingStateSchema = z
  .object({
    kind: existingNodeKindResponseSchema,
    digest: sha256HexSchema.nullable(),
    identity: nodeIdentitySchema.nullable(),
    mode: posixModeSchema.nullable(),
    linkTarget: z.string().nullable(),
  })
  .superRefine((value, ctx) => {
    if (value.linkTarget !== null) {
      const issue = relativeLogicalPathIssue(value.linkTarget);
      if (issue) fail(ctx, issue, ['linkTarget']);
    }
    const classified = classifyPreserved(value.kind, EXISTING_NODE_KINDS);
    if ('unknown' in classified) return;
    const kind = classified.known;
    if (kind === 'absent') {
      if (value.digest !== null || value.identity !== null || value.mode !== null || value.linkTarget !== null) {
        fail(ctx, 'absent state must have null digest, identity, mode, and linkTarget');
      }
      return;
    }
    if (value.identity === null || value.mode === null) {
      fail(ctx, `${kind} state requires identity and mode`);
      return;
    }
    if (kind === 'file' && (value.digest === null || value.linkTarget !== null)) {
      fail(ctx, 'file state requires digest and a null linkTarget');
      return;
    }
    if (kind === 'directory' && value.linkTarget !== null) {
      fail(ctx, 'directory state requires a null linkTarget');
      return;
    }
    if (kind === 'symlink') {
      if (value.linkTarget === null) {
        fail(ctx, 'symlink state requires linkTarget');
        return;
      }
      const issue = relativeLogicalPathIssue(value.linkTarget);
      if (issue) fail(ctx, issue, ['linkTarget']);
    }
  });
export type ExpectedExistingState = z.infer<typeof expectedExistingStateSchema>;

export const planOperationSchema = z.object({
  id: idSchema,
  kind: localOperationKindResponseSchema,
  logicalPath: logicalPathSchema,
  expectedExistingState: expectedExistingStateSchema,
  outputDigest: sha256HexSchema.nullable(),
  ownerIds: z.array(idSchema).min(1),
  artifactId: idSchema.nullable(),
  adapterDigest: sha256HexSchema.nullable(),
});
export type PlanOperation = z.infer<typeof planOperationSchema>;

export const semanticGapDiagnosticSchema = z.object({
  code: z.literal('CROSS_READER_SEMANTIC_GAP'),
  reader: z.string().min(1),
  semantic: z.string().min(1),
  expression: semanticExpressionResponseSchema,
  evidenceKind: evidenceKindResponseSchema.nullable(),
  message: z.string().min(1),
  requiredSemantics: requiredSemanticsSchema,
});
export type SemanticGapDiagnostic = z.infer<typeof semanticGapDiagnosticSchema>;

const generationRefSchema = z.object({
  id: idSchema,
  generation: generationSchema,
});

function generationSnapshotObject(strict: boolean) {
  const ref = strict ? generationRefSchema.strict() : generationRefSchema;
  const object = z.object({
    bindings: z.array(ref),
    subscriptions: z.array(ref),
    deviceProjects: z.array(ref),
    agentProfiles: z.array(ref),
  });
  return strict ? object.strict() : object;
}

export const generationSnapshotRequestSchema = generationSnapshotObject(true);
export const generationSnapshotSchema = generationSnapshotObject(false);
export type GenerationSnapshot = z.infer<typeof generationSnapshotSchema>;

export const deploymentPlanSchema = z
  .object({
    id: idSchema,
    deviceId: idSchema,
    localInstanceId: idSchema,
    planDigest: sha256HexSchema,
    expiresAt: isoDateTimeSchema,
    ownerSetDigest: sha256HexSchema,
    ownerSet: z.array(ownerSetMemberSchema).min(1),
    targetGroupId: z.string(),
    localMappingGeneration: generationSchema,
    rootIdentityDigest: sha256HexSchema,
    generations: generationSnapshotSchema,
    capabilitySnapshotDigest: sha256HexSchema,
    operations: z.array(planOperationSchema).min(1),
    diagnostics: z.array(semanticGapDiagnosticSchema),
  })
  .superRefine((value, ctx) => {
    const issue = targetGroupIdIssue(value.targetGroupId);
    if (issue) fail(ctx, issue, ['targetGroupId']);
    if (canonicalOwnerSetDigest(value.ownerSet) !== value.ownerSetDigest) {
      fail(ctx, 'ownerSetDigest does not match ownerSet', ['ownerSetDigest']);
    }
  });
export type DeploymentPlan = z.infer<typeof deploymentPlanSchema>;

function baselineObject(strict: boolean) {
  const path = strict ? logicalPathRequestSchema : logicalPathSchema;
  const object = z.object({
    baselineId: idSchema,
    digest: sha256HexSchema,
    originallyPresent: z.boolean(),
    logicalPath: path,
    ownerIds: z.array(idSchema).min(1),
  });
  return strict ? object.strict() : object;
}

function preimageObject(strict: boolean) {
  const path = strict ? logicalPathRequestSchema : logicalPathSchema;
  const phase = strict ? deploymentPhaseSchema : deploymentPhaseResponseSchema;
  const object = z.object({
    preimageId: idSchema,
    digest: sha256HexSchema,
    phase,
    logicalPath: path,
    capturedAt: isoDateTimeSchema,
  });
  return strict ? object.strict() : object;
}

export const ownershipBaselineSummaryRequestSchema = baselineObject(true);
export const ownershipBaselineSummarySchema = baselineObject(false);
export type OwnershipBaselineSummary = z.infer<typeof ownershipBaselineSummarySchema>;

export const transactionPreimageSummaryRequestSchema = preimageObject(true);
export const transactionPreimageSummarySchema = preimageObject(false);
export type TransactionPreimageSummary = z.infer<typeof transactionPreimageSummarySchema>;

export const beginDeploymentRequestSchema = z
  .object({
    planDigest: sha256HexSchema,
    ownerSetDigest: sha256HexSchema,
    generations: generationSnapshotRequestSchema,
    localMappingGeneration: generationSchema,
    rootIdentityDigest: sha256HexSchema,
    ownershipBaseline: ownershipBaselineSummaryRequestSchema.nullable(),
    transactionPreimage: transactionPreimageSummaryRequestSchema.nullable(),
  })
  .strict();
export type BeginDeploymentRequest = z.infer<typeof beginDeploymentRequestSchema>;

export const beginDeploymentResponseSchema = z.object({
  attemptId: idSchema,
  planId: idSchema,
  acceptedGenerationSnapshot: generationSnapshotSchema,
  startBefore: isoDateTimeSchema,
  phase: deploymentPhaseResponseSchema,
});
export type BeginDeploymentResponse = z.infer<typeof beginDeploymentResponseSchema>;

const receiptFileHashSchema = z.object({
  logicalPath: logicalPathSchema,
  digest: sha256HexSchema,
});

export const deploymentReceiptSchema = z.object({
  id: idSchema,
  planId: idSchema,
  operationId: idSchema,
  attemptId: idSchema,
  phase: deploymentPhaseResponseSchema,
  groupId: z.string().min(1),
  ownerSetDigest: sha256HexSchema,
  outputDigest: sha256HexSchema.nullable(),
  fileHashes: z.array(receiptFileHashSchema),
  managementState: managementStateResponseSchema,
  discoveryState: discoveryStateResponseSchema,
  discoverySource: z.string().nullable(),
  runtimeState: runtimeStateResponseSchema,
  error: z
    .object({
      code: errorCodeResponseSchema,
      message: z.string().min(1),
      details: jsonValueSchema,
    })
    .nullable(),
  appliedAt: isoDateTimeSchema,
  ownershipBaseline: ownershipBaselineSummarySchema.nullable(),
  transactionPreimage: transactionPreimageSummarySchema.nullable(),
}).superRefine((value, ctx) => {
  const issue = targetGroupIdIssue(value.groupId);
  if (issue) fail(ctx, issue, ['groupId']);
});
export type DeploymentReceipt = z.infer<typeof deploymentReceiptSchema>;

export const desiredStateSchema = z.object({
  deviceId: idSchema,
  cursor: cursorSchema,
  generatedAt: isoDateTimeSchema,
  bindings: z.array(bindingSchema),
  subscriptions: z.array(deviceSubscriptionSchema),
  deviceProjects: z.array(deviceProjectSchema),
  agentProfiles: z.array(agentProfileSchema),
  artifacts: z.array(artifactSchema),
});
export type DesiredState = z.infer<typeof desiredStateSchema>;

const syncChangeSchema = z.object({
  sequence: cursorSchema,
  resource: syncResourceResponseSchema,
  resourceId: idSchema.nullable(),
  revisionId: idSchema.nullable(),
  op: syncOpResponseSchema,
  occurredAt: isoDateTimeSchema,
});
export type SyncChange = z.infer<typeof syncChangeSchema>;

export const syncPageSchema = z.object({
  cursor: cursorSchema,
  resetRequired: z.boolean(),
  more: z.boolean(),
  changes: z.array(syncChangeSchema),
});
export type SyncPage = z.infer<typeof syncPageSchema>;
