import {
  AGENT_PRODUCTS,
  canonicalOwnerSetDigest,
  deploymentPlanSchema,
  isAdditionalSkillRoot,
  type DeploymentPlan,
  type ExpectedExistingState,
  type GenerationSnapshot,
  type LogicalRoot,
  type OwnerSetMember,
  type RequiredSemantics,
  type SemanticExpression,
  type SemanticGapDiagnostic,
} from '@agent-hub/dto';
import { canonicalJson, sha256Hex } from '../revisions/canonical.js';

/**
 * Planning decisions frozen by the deployment protocol:
 * - One physical group, every live owner, one operation when desired bytes and required semantics agree.
 * - ownerSetDigest is @agent-hub/dto canonicalOwnerSetDigest. Another owner's observed digest is not a desired conflict.
 * - Uncompiled revisions and revisions without an official source object return PENDING_COMPILATION and do not replace the old package.
 * - Binding target/strategy, subscription membership, project mapping, profile/home, and follow-latest resolution each bump a desired generation.
 * - begin compares planDigest, ownerSetDigest, generations, localMappingGeneration, and rootIdentityDigest. Any change is STALE_PLAN even when the file hash matches and the plan has not expired.
 * - The same Idempotency-Key replays. A started attempt can be retried. An expired attempt that never started writing is not executed.
 * - A late receipt stores the frozen observed revision. It does not satisfy a newer desired, and an older receipt cannot roll a newer observed back.
 * - Skill requiredSemantics are checked for every effective reader. Equal bytes do not close CROSS_READER_SEMANTIC_GAP.
 * - Install paths are logical roots only. Direct-scanner unbind keeps the row and may stay expectedVisible.
 * - Sync cursors are decimal strings. An unknown since asks for a reset. Events carry ids, not bodies.
 * The compiler deployment gate is intentionally not consulted here. HTTP begin checks it before inserting an attempt.
 */

const DIRECT_PROJECT_SCANNERS = ['codex', 'grok', 'antigravity'] as const;
const DIRECT_USER_SCANNERS = ['codex', 'grok'] as const;
const KNOWN_PRODUCTS = new Set<string>(AGENT_PRODUCTS);
const APPLIED_PHASES = new Set(['filesApplied', 'pendingReload', 'verified', 'partiallyApplied']);
const STARTED_PHASES = new Set([
  'applying',
  'filesApplied',
  'pendingReload',
  'verified',
  'partiallyApplied',
  'conflict',
  'failed',
  'recoveryRequired',
]);

export interface PlanOwnerInput {
  ownerId: string;
  generation: string;
  resolvedRevisionId: string;
  /** Compiled artifact digest. Null when the revision cannot be installed yet. */
  desiredDigest: string | null;
  semantics: string;
  requiredSemantics: RequiredSemantics;
  sourceReady: boolean;
  compiled: boolean;
  artifactId: string | null;
  adapterDigest: string | null;
  /** Discovery of what is on disk. Never compared as the desired bytes. */
  observedDigest: string | null;
}

export interface PlanGroupInput {
  assetKind: string;
  logicalPath: { root: string; relativePath: string };
  owners: readonly PlanOwnerInput[];
  expectedExistingState: ExpectedExistingState;
  discoveredReaders: readonly string[];
  requestedProducts: readonly string[];
  capabilitySnapshotDigest: string;
  localMappingGeneration: string;
  rootIdentityDigest: string;
  generations: GenerationSnapshot;
  deviceId: string;
  localInstanceId: string;
  targetGroupId: string;
  expiresAt: string;
  operationId: string;
  planId: string;
  /** Development sandbox only. Does not claim readers preserve required semantics. */
  localDebug?: boolean;
}

export interface PlanFailure {
  ok: false;
  code: 'TARGET_PATH_CONFLICT' | 'PENDING_COMPILATION' | 'CROSS_READER_SEMANTIC_GAP' | 'PRECONDITION_FAILED';
  replacesPackage: false;
  diagnostics: SemanticGapDiagnostic[];
}

export interface PlanSuccess {
  ok: true;
  plan: DeploymentPlan;
  profiles: { product: string; assetKind: string }[];
  outputDigest: string | null;
}

export function incrementDecimal(current: string): string {
  if (!/^(0|[1-9][0-9]*)$/.test(current)) throw new Error('decimal string is invalid');
  return (BigInt(current) + 1n).toString();
}

export function compareDecimal(left: string, right: string): number {
  const a = BigInt(left);
  const b = BigInt(right);
  if (a < b) return -1;
  if (a > b) return 1;
  return 0;
}

export function semanticsText(value: RequiredSemantics | null): string {
  const semantics = value ?? {
    invocation: 'modelSelectable' as const,
    toolAuthorization: false,
    subAgent: false,
    dynamicPreprocess: false,
  };
  return JSON.stringify({
    invocation: semantics.invocation,
    toolAuthorization: semantics.toolAuthorization,
    subAgent: semantics.subAgent,
    dynamicPreprocess: semantics.dynamicPreprocess,
  });
}

export function automaticReaders(root: string): readonly string[] {
  if (root === 'agentsProjectSkills') return DIRECT_PROJECT_SCANNERS;
  if (root === 'agentsUserSkills') return DIRECT_USER_SCANNERS;
  return [];
}

export function effectiveReaders(root: string, requestedProducts: readonly string[], discoveredReaders: readonly string[]): string[] {
  const readers = new Set<string>(automaticReaders(root));
  for (const product of requestedProducts) readers.add(product);
  for (const reader of discoveredReaders) readers.add(reader);
  return [...readers].sort();
}

export function visibilityAfterUnbind(input: {
  product: string;
  root: string;
  sharedPackageRemains: boolean;
}): { managementState: 'unbound'; discoveryState: 'expectedVisible' | 'expectedNotVisible' } {
  const direct =
    (input.root === 'agentsProjectSkills' && (DIRECT_PROJECT_SCANNERS as readonly string[]).includes(input.product)) ||
    (input.root === 'agentsUserSkills' && (DIRECT_USER_SCANNERS as readonly string[]).includes(input.product));
  if (direct && input.sharedPackageRemains) {
    return { managementState: 'unbound', discoveryState: 'expectedVisible' };
  }
  return { managementState: 'unbound', discoveryState: 'expectedNotVisible' };
}

export function operationKindFor(root: string, assetKind: string): DeploymentPlan['operations'][number]['kind'] | null {
  if (
    ['agentsProjectSkills', 'agentsUserSkills', 'claudeProjectSkills', 'claudeUserSkills', 'antigravityUserSkills'].includes(root) ||
    isAdditionalSkillRoot(root)
  ) {
    return 'replaceManagedDirectory';
  }
  if (root === 'claudeProjectSkillLink' || root === 'claudeUserSkillLink') return 'createSkillSymlink';
  if (root === 'antigravityUserSkillsManifest') return 'addAntigravityManifestEntry';
  if (root === 'codexUserPresetSlot' || root === 'codexProjectPresetSlot') return 'upsertCodexPresetKeys';
  if (assetKind === 'prompt') return null;
  if (assetKind === 'command' || assetKind === 'rule' || assetKind === 'skill') return 'upsertManagedFile';
  return null;
}

function ownerLine(member: OwnerSetMember): string {
  return JSON.stringify([member.ownerId, member.generation, member.resolvedRevisionId, member.digest, member.semantics]);
}

function sortOwners(members: readonly OwnerSetMember[]): OwnerSetMember[] {
  return [...members].sort((left, right) => {
    const a = ownerLine(left);
    const b = ownerLine(right);
    if (a < b) return -1;
    if (a > b) return 1;
    return 0;
  });
}

function snapshotKey(snapshot: GenerationSnapshot): string {
  const sortRefs = (refs: GenerationSnapshot['bindings']) =>
    [...refs].sort((left, right) => (left.id < right.id ? -1 : left.id > right.id ? 1 : 0));
  return JSON.stringify({
    bindings: sortRefs(snapshot.bindings),
    subscriptions: sortRefs(snapshot.subscriptions),
    deviceProjects: sortRefs(snapshot.deviceProjects),
    agentProfiles: sortRefs(snapshot.agentProfiles),
  });
}

function skillConstraintDiagnostics(readers: readonly string[], required: RequiredSemantics): SemanticGapDiagnostic[] {
  const constraints: { semantic: string; expression: SemanticExpression; evidenceKind: 'source' | null; message: string }[] = [];
  if (required.invocation === 'userOnly') {
    constraints.push({
      semantic: 'invocation:userOnly',
      expression: 'unknown',
      evidenceKind: null,
      message: 'Required user-only invocation has no verified reader expression. Check the asset invocation requirement and native invocation fields; explicitly edit incorrect requirements before planning again.',
    });
  }
  if (required.toolAuthorization) {
    constraints.push({
      semantic: 'toolAuthorization',
      expression: 'unknown',
      evidenceKind: null,
      message: 'Required tool authorization has no proven expression for every reader.',
    });
  }
  if (required.subAgent) {
    constraints.push({
      semantic: 'subAgent',
      expression: 'unknown',
      evidenceKind: null,
      message: 'Required sub-agent behavior has no proven expression for every reader.',
    });
  }
  if (required.dynamicPreprocess) {
    constraints.push({
      semantic: 'dynamicPreprocess',
      expression: 'unknown',
      evidenceKind: null,
      message: 'Required dynamic preprocessing has no proven expression for every reader.',
    });
  }
  const diagnostics: SemanticGapDiagnostic[] = [];
  for (const reader of readers) {
    if (!KNOWN_PRODUCTS.has(reader)) {
      diagnostics.push({
        code: 'CROSS_READER_SEMANTIC_GAP',
        reader,
        semantic: 'reader',
        expression: 'unknown',
        evidenceKind: null,
        message: 'An unrecognized reader has no proven default. Equal bytes are not compatibility.',
        requiredSemantics: required,
      });
      continue;
    }
    for (const constraint of constraints) {
      diagnostics.push({
        code: 'CROSS_READER_SEMANTIC_GAP',
        reader,
        semantic: constraint.semantic,
        expression: constraint.expression,
        evidenceKind: constraint.evidenceKind,
        message: `${reader} has no verified expression for ${constraint.semantic}. ${constraint.message}`,
        requiredSemantics: required,
      });
    }
  }
  return diagnostics;
}

export function planPhysicalGroup(input: PlanGroupInput): PlanSuccess | PlanFailure {
  if (input.owners.length === 0) {
    return { ok: false, code: 'PRECONDITION_FAILED', replacesPackage: false, diagnostics: [] };
  }
  const kind = operationKindFor(input.logicalPath.root, input.assetKind);
  if (kind === null) {
    return { ok: false, code: 'PRECONDITION_FAILED', replacesPackage: false, diagnostics: [] };
  }
  if (input.owners.some((owner) => !owner.sourceReady || !owner.compiled || owner.desiredDigest === null)) {
    return { ok: false, code: 'PENDING_COMPILATION', replacesPackage: false, diagnostics: [] };
  }
  const first = input.owners[0];
  if (!first || first.desiredDigest === null) {
    return { ok: false, code: 'PENDING_COMPILATION', replacesPackage: false, diagnostics: [] };
  }
  const digest = first.desiredDigest;
  const semantics = first.semantics;
  // Conflict is between desired content and required semantics only. observedDigest is ignored.
  if (
    input.owners.some(
      (owner) => owner.desiredDigest !== digest || owner.semantics !== semantics || owner.adapterDigest !== first.adapterDigest,
    )
  ) {
    return { ok: false, code: 'TARGET_PATH_CONFLICT', replacesPackage: false, diagnostics: [] };
  }
  if (input.assetKind === 'skill' && input.localDebug !== true) {
    const readers = effectiveReaders(input.logicalPath.root, input.requestedProducts, input.discoveredReaders);
    const diagnostics = skillConstraintDiagnostics(readers, first.requiredSemantics);
    if (diagnostics.length > 0) {
      return { ok: false, code: 'CROSS_READER_SEMANTIC_GAP', replacesPackage: false, diagnostics };
    }
  }
  const ownerSet = sortOwners(
    input.owners.map((owner) => ({
      ownerId: owner.ownerId,
      generation: owner.generation,
      resolvedRevisionId: owner.resolvedRevisionId,
      digest,
      semantics,
    })),
  );
  const ownerSetDigest = canonicalOwnerSetDigest(ownerSet);
  const profiles = [...new Set(input.requestedProducts)].sort().map((product) => ({
    product,
    assetKind: input.assetKind,
  }));
  const operation = {
    id: input.operationId,
    kind,
    logicalPath: {
      root: input.logicalPath.root as LogicalRoot,
      relativePath: input.logicalPath.relativePath,
    },
    expectedExistingState: input.expectedExistingState,
    outputDigest: digest,
    ownerIds: ownerSet.map((owner) => owner.ownerId),
    artifactId: first.artifactId,
    adapterDigest: first.adapterDigest,
  };
  const unsigned = {
    id: input.planId,
    deviceId: input.deviceId,
    localInstanceId: input.localInstanceId,
    expiresAt: input.expiresAt,
    ownerSetDigest,
    ownerSet,
    targetGroupId: input.targetGroupId,
    localMappingGeneration: input.localMappingGeneration,
    rootIdentityDigest: input.rootIdentityDigest,
    generations: input.generations,
    capabilitySnapshotDigest: input.capabilitySnapshotDigest,
    operations: [operation],
    diagnostics: [],
  };
  const planDigest = sha256Hex(canonicalJson(unsigned));
  const plan = deploymentPlanSchema.parse({ ...unsigned, planDigest });
  return { ok: true, plan, profiles, outputDigest: digest };
}

export interface FrozenBeginView {
  planDigest: string;
  ownerSetDigest: string;
  generations: GenerationSnapshot;
  localMappingGeneration: string;
  rootIdentityDigest: string;
  outputDigest: string | null;
}

export interface BeginAttemptState {
  requestHash: string;
  writingStarted: boolean;
  startBefore: string;
}

export function assessBegin(input: {
  now: string;
  planExpiresAt: string;
  frozen: FrozenBeginView;
  request: FrozenBeginView & { requestHash: string };
  current: FrozenBeginView;
  attempt: BeginAttemptState | null;
}): { action: 'replay' | 'create' } | { action: 'reject'; code: 'STALE_PLAN' | 'IDEMPOTENCY_REPLAY' } {
  const requestMatches = sameBeginView(input.request, input.frozen);
  const currentMatches = sameBeginView(input.current, input.frozen);
  const expired = Date.parse(input.now) >= Date.parse(input.planExpiresAt);
  if (input.attempt) {
    if (input.attempt.requestHash !== input.request.requestHash) return { action: 'reject', code: 'IDEMPOTENCY_REPLAY' };
    if (input.attempt.writingStarted) return { action: 'replay' };
    const credentialExpired = Date.parse(input.now) >= Date.parse(input.attempt.startBefore);
    if (credentialExpired || expired || !requestMatches || !currentMatches) return { action: 'reject', code: 'STALE_PLAN' };
    return { action: 'replay' };
  }
  if (expired || !requestMatches || !currentMatches) return { action: 'reject', code: 'STALE_PLAN' };
  return { action: 'create' };
}

function sameBeginView(left: FrozenBeginView, right: FrozenBeginView): boolean {
  return (
    left.planDigest === right.planDigest &&
    left.ownerSetDigest === right.ownerSetDigest &&
    left.localMappingGeneration === right.localMappingGeneration &&
    left.rootIdentityDigest === right.rootIdentityDigest &&
    snapshotKey(left.generations) === snapshotKey(right.generations)
  );
}

export interface ObservedMark {
  generation: string;
  resolvedRevisionId: string;
  digest: string;
  appliedAt: string;
  planId: string;
}

/** Keep the newer frozen observation. Receipts never copy the current desired revision into observed. */
export function foldObserved(current: ObservedMark | null, incoming: ObservedMark): ObservedMark {
  if (!current) return incoming;
  const generation = compareDecimal(incoming.generation, current.generation);
  if (generation < 0) return current;
  if (generation === 0 && incoming.appliedAt < current.appliedAt) return current;
  if (generation === 0 && incoming.appliedAt === current.appliedAt) return current;
  return incoming;
}

export function desiredSatisfied(desiredRevisionId: string, observed: ObservedMark | null): boolean {
  return observed !== null && observed.resolvedRevisionId === desiredRevisionId;
}

export function receiptAdvancesObserved(phase: string): boolean {
  return APPLIED_PHASES.has(phase);
}

export function receiptMarksWritingStarted(phase: string): boolean {
  return STARTED_PHASES.has(phase);
}

export function syncSinceValid(current: string, since: string, oldest: string | null): boolean {
  if (!/^(0|[1-9][0-9]*)$/.test(current) || !/^(0|[1-9][0-9]*)$/.test(since)) return false;
  if (compareDecimal(since, current) > 0) return false;
  if (since === '0') return true;
  if (oldest === null) return false;
  return compareDecimal(since, oldest) >= 0;
}

export function nativeEntryIssue(value: string): string | null {
  if (value.includes('\0') || value.startsWith('/') || value.includes('\\') || value.includes('..') || /^[A-Za-z]:/.test(value)) {
    return 'nativeEntry must be a logical name, not a filesystem path';
  }
  return null;
}
