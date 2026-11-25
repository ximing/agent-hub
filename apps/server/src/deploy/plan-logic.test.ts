import { readFileSync } from 'node:fs';
import { canonicalOwnerSetDigest, type GenerationSnapshot, type RequiredSemantics } from '@agent-hub/dto';
import { describe, expect, it } from 'vitest';
import {
  assessBegin,
  compareDecimal,
  desiredSatisfied,
  effectiveReaders,
  foldObserved,
  incrementDecimal,
  nativeEntryIssue,
  planPhysicalGroup,
  syncSinceValid,
  visibilityAfterUnbind,
  type PlanGroupInput,
  type PlanOwnerInput,
} from './plan-logic.js';

const OWNER_A = '77777777-7777-4777-8777-777777777777';
const OWNER_B = '15151515-1515-4151-8151-151515151515';
const REV_1 = '33333333-3333-4333-8333-333333333333';
const REV_2 = '44444444-4444-4444-8444-444444444444';
const DEVICE = '66666666-6666-4666-8666-666666666666';
const INSTANCE = '13131313-1313-4131-8131-131313131313';
const SUB = '88888888-8888-4888-8888-888888888888';
const PROJECT = '14141414-1414-4141-8141-141414141414';
const PROFILE = '99999999-9999-4999-8999-999999999999';
const D1 = '11'.repeat(32);
const D2 = '22'.repeat(32);
const OBSERVED = '33'.repeat(32);
const ROOT = '44'.repeat(32);
const CAP = '55'.repeat(32);
const HASH = '66'.repeat(32);

const permissive: RequiredSemantics = {
  invocation: 'modelSelectable',
  toolAuthorization: false,
  subAgent: false,
  dynamicPreprocess: false,
};
const userOnly: RequiredSemantics = {
  invocation: 'userOnly',
  toolAuthorization: false,
  subAgent: false,
  dynamicPreprocess: false,
};

function owner(overrides: Partial<PlanOwnerInput> & Pick<PlanOwnerInput, 'ownerId' | 'resolvedRevisionId' | 'desiredDigest'>): PlanOwnerInput {
  return {
    generation: '2',
    semantics: '{"invocation":"modelSelectable","toolAuthorization":false,"subAgent":false,"dynamicPreprocess":false}',
    requiredSemantics: permissive,
    sourceReady: true,
    compiled: true,
    artifactId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    adapterDigest: HASH,
    observedDigest: null,
    ...overrides,
  };
}

function generations(bindingGeneration = '2', subscriptionGeneration = '1'): GenerationSnapshot {
  return {
    bindings: [
      { id: OWNER_A, generation: bindingGeneration },
      { id: OWNER_B, generation: bindingGeneration },
    ],
    subscriptions: [{ id: SUB, generation: subscriptionGeneration }],
    deviceProjects: [{ id: PROJECT, generation: '1' }],
    agentProfiles: [{ id: PROFILE, generation: '1' }],
  };
}

function group(owners: PlanOwnerInput[], overrides: Partial<PlanGroupInput> = {}): PlanGroupInput {
  return {
    assetKind: 'skill',
    logicalPath: { root: 'agentsProjectSkills', relativePath: 'ah-review' },
    owners,
    expectedExistingState: { kind: 'absent', digest: null, identity: null, mode: null, linkTarget: null },
    discoveredReaders: [],
    requestedProducts: ['codex'],
    capabilitySnapshotDigest: CAP,
    localMappingGeneration: '4',
    rootIdentityDigest: ROOT,
    generations: generations(),
    deviceId: DEVICE,
    localInstanceId: INSTANCE,
    targetGroupId: 'tg-skills',
    expiresAt: '2026-11-23T13:00:00.000Z',
    operationId: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    planId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    ...overrides,
  };
}

describe('D-01 follow-latest aggregation', () => {
  it('plans one operation for both owners and ignores the other observed digest', () => {
    const planned = planPhysicalGroup(
      group([
        owner({ ownerId: OWNER_A, resolvedRevisionId: REV_2, desiredDigest: D2, observedDigest: D1 }),
        owner({ ownerId: OWNER_B, resolvedRevisionId: REV_2, desiredDigest: D2, observedDigest: OBSERVED }),
      ]),
    );
    expect(planned.ok).toBe(true);
    if (!planned.ok) return;
    expect(planned.plan.operations).toHaveLength(1);
    expect(planned.plan.operations[0]?.ownerIds.sort()).toEqual([OWNER_A, OWNER_B].sort());
    expect(planned.plan.operations[0]?.outputDigest).toBe(D2);
    expect(planned.plan.operations[0]?.expectedExistingState.digest).toBeNull();
    expect(planned.outputDigest).not.toBe(D1);
    expect(planned.plan.ownerSetDigest).toBe(canonicalOwnerSetDigest(planned.plan.ownerSet));
    expect(planned.plan.ownerSet.map((member) => member.resolvedRevisionId)).toEqual([REV_2, REV_2]);
  });
});

describe('D-02 pinned and follow-latest conflict', () => {
  it('returns TARGET_PATH_CONFLICT without using the shared observed digest as success', () => {
    const planned = planPhysicalGroup(
      group([
        owner({ ownerId: OWNER_A, resolvedRevisionId: REV_1, desiredDigest: D1, generation: '3', observedDigest: D2 }),
        owner({ ownerId: OWNER_B, resolvedRevisionId: REV_2, desiredDigest: D2, generation: '4', observedDigest: D2 }),
      ]),
    );
    expect(planned.ok).toBe(false);
    if (planned.ok) return;
    expect(planned.code).toBe('TARGET_PATH_CONFLICT');
    expect(planned.replacesPackage).toBe(false);
    expect(planned.diagnostics).toEqual([]);
  });
});

describe('D-03 stale owner set and pending compilation', () => {
  it('changes ownerSetDigest when an owner appears and refuses an uncompiled replacement', () => {
    const first = planPhysicalGroup(group([owner({ ownerId: OWNER_A, resolvedRevisionId: REV_1, desiredDigest: D1 })]));
    const second = planPhysicalGroup(
      group(
        [
          owner({ ownerId: OWNER_A, resolvedRevisionId: REV_1, desiredDigest: D1 }),
          owner({ ownerId: OWNER_B, resolvedRevisionId: REV_1, desiredDigest: D1 }),
        ],
        { generations: generations('3') },
      ),
    );
    expect(first.ok && second.ok).toBe(true);
    if (!first.ok || !second.ok) return;
    expect(second.plan.ownerSetDigest).not.toBe(first.plan.ownerSetDigest);
    const decision = assessBegin({
      now: '2026-11-23T12:00:00.000Z',
      planExpiresAt: '2026-11-23T13:00:00.000Z',
      frozen: view(first.plan),
      request: { ...view(first.plan), requestHash: HASH },
      current: view(second.plan),
      attempt: null,
    });
    expect(decision).toEqual({ action: 'reject', code: 'STALE_PLAN' });

    const pending = planPhysicalGroup(
      group([
        owner({
          ownerId: OWNER_A,
          resolvedRevisionId: REV_2,
          desiredDigest: null,
          sourceReady: false,
          compiled: false,
          observedDigest: D1,
        }),
      ]),
    );
    expect(pending.ok).toBe(false);
    if (pending.ok) return;
    expect(pending.code).toBe('PENDING_COMPILATION');
    expect(pending.replacesPackage).toBe(false);
  });
});

describe('D-04 stale plan with the same file hash', () => {
  const frozen = {
    planDigest: HASH,
    ownerSetDigest: HASH,
    generations: generations(),
    localMappingGeneration: '4',
    rootIdentityDigest: ROOT,
    outputDigest: D1,
  };
  const now = '2026-11-23T12:00:00.000Z';
  const planExpiresAt = '2026-11-23T13:00:00.000Z';

  it.each([
    ['subscription', { ...frozen.generations, subscriptions: [{ id: SUB, generation: '2' }] }],
    ['device project', { ...frozen.generations, deviceProjects: [{ id: PROJECT, generation: '2' }] }],
    ['profile', { ...frozen.generations, agentProfiles: [{ id: PROFILE, generation: '2' }] }],
    ['pinned binding', { ...frozen.generations, bindings: [{ id: OWNER_A, generation: '9' }, { id: OWNER_B, generation: '2' }] }],
  ])('returns STALE_PLAN when %s changes even if the output digest matches', (_label, nextGenerations) => {
    const decision = assessBegin({
      now,
      planExpiresAt,
      frozen,
      request: { ...frozen, requestHash: HASH },
      current: { ...frozen, generations: nextGenerations, outputDigest: D1 },
      attempt: null,
    });
    expect(decision).toEqual({ action: 'reject', code: 'STALE_PLAN' });
  });

  it('returns STALE_PLAN when home or root identity changes before expiry', () => {
    const decision = assessBegin({
      now,
      planExpiresAt,
      frozen,
      request: { ...frozen, rootIdentityDigest: D2, requestHash: HASH },
      current: frozen,
      attempt: null,
    });
    expect(decision).toEqual({ action: 'reject', code: 'STALE_PLAN' });
  });
});

describe('D-05 begin retry and late receipt', () => {
  const frozen = {
    planDigest: HASH,
    ownerSetDigest: HASH,
    generations: generations(),
    localMappingGeneration: '4',
    rootIdentityDigest: ROOT,
    outputDigest: D1,
  };

  it('replays a live attempt, rejects an unstarted expired attempt, and retries a started one', () => {
    expect(
      assessBegin({
        now: '2026-11-23T12:00:00.000Z',
        planExpiresAt: '2026-11-23T13:00:00.000Z',
        frozen,
        request: { ...frozen, requestHash: HASH },
        current: frozen,
        attempt: null,
      }),
    ).toEqual({ action: 'create' });
    expect(
      assessBegin({
        now: '2026-11-23T12:00:00.000Z',
        planExpiresAt: '2026-11-23T13:00:00.000Z',
        frozen,
        request: { ...frozen, requestHash: HASH },
        current: frozen,
        attempt: { requestHash: HASH, writingStarted: false, startBefore: '2026-11-23T12:05:00.000Z' },
      }),
    ).toEqual({ action: 'replay' });
    expect(
      assessBegin({
        now: '2026-11-23T12:06:00.000Z',
        planExpiresAt: '2026-11-23T13:00:00.000Z',
        frozen,
        request: { ...frozen, requestHash: HASH },
        current: frozen,
        attempt: { requestHash: HASH, writingStarted: false, startBefore: '2026-11-23T12:05:00.000Z' },
      }),
    ).toEqual({ action: 'reject', code: 'STALE_PLAN' });
    expect(
      assessBegin({
        now: '2026-11-23T12:30:00.000Z',
        planExpiresAt: '2026-11-23T12:10:00.000Z',
        frozen,
        request: { ...frozen, requestHash: HASH },
        current: { ...frozen, generations: generations('8') },
        attempt: { requestHash: HASH, writingStarted: true, startBefore: '2026-11-23T12:05:00.000Z' },
      }),
    ).toEqual({ action: 'replay' });
    expect(
      assessBegin({
        now: '2026-11-23T12:00:00.000Z',
        planExpiresAt: '2026-11-23T13:00:00.000Z',
        frozen,
        request: { ...frozen, requestHash: D1 },
        current: frozen,
        attempt: { requestHash: HASH, writingStarted: false, startBefore: '2026-11-23T12:05:00.000Z' },
      }),
    ).toEqual({ action: 'reject', code: 'IDEMPOTENCY_REPLAY' });
  });

  it('keeps a late receipt on the frozen revision and does not roll back a newer observed', () => {
    const older = foldObserved(null, {
      generation: '2',
      resolvedRevisionId: REV_1,
      digest: D1,
      appliedAt: '2026-11-23T12:00:00.000Z',
      planId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    });
    expect(desiredSatisfied(REV_2, older)).toBe(false);
    const newer = foldObserved(older, {
      generation: '3',
      resolvedRevisionId: REV_2,
      digest: D2,
      appliedAt: '2026-11-23T12:05:00.000Z',
      planId: 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    });
    const rolled = foldObserved(newer, {
      generation: '2',
      resolvedRevisionId: REV_1,
      digest: D1,
      appliedAt: '2026-11-23T12:06:00.000Z',
      planId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    });
    expect(rolled.resolvedRevisionId).toBe(REV_2);
    expect(desiredSatisfied(REV_2, rolled)).toBe(true);
    expect(desiredSatisfied(REV_2, older)).toBe(false);
  });
});

describe('readers, paths, and sync cursors', () => {
  it('keeps unverified user-only invocation closed for an isolated native Claude directory', () => {
    const input = group([owner({ ownerId: OWNER_A, resolvedRevisionId: REV_1, desiredDigest: D1, requiredSemantics: userOnly, semantics: JSON.stringify(userOnly) })], {
      logicalPath: { root: 'claudeUserSkills', relativePath: 'ah-review' }, requestedProducts: ['claude'],
    });
    const rejected = planPhysicalGroup(input);
    expect(rejected).toMatchObject({ ok: false, code: 'CROSS_READER_SEMANTIC_GAP', replacesPackage: false,
      diagnostics: [{ reader: 'claude', semantic: 'invocation:userOnly', expression: 'unknown', evidenceKind: null, requiredSemantics: userOnly }] });
    expect(planPhysicalGroup({ ...input, owners: [owner({ ownerId: OWNER_A, resolvedRevisionId: REV_1, desiredDigest: D1 })] }).ok).toBe(true);
  });

  it('rejects equal skill bytes when a reader cannot preserve userOnly', () => {
    const planned = planPhysicalGroup(
      group([
        owner({
          ownerId: OWNER_A,
          resolvedRevisionId: REV_1,
          desiredDigest: D1,
          requiredSemantics: userOnly,
          semantics: '{"invocation":"userOnly","toolAuthorization":false,"subAgent":false,"dynamicPreprocess":false}',
        }),
        owner({
          ownerId: OWNER_B,
          resolvedRevisionId: REV_1,
          desiredDigest: D1,
          requiredSemantics: userOnly,
          semantics: '{"invocation":"userOnly","toolAuthorization":false,"subAgent":false,"dynamicPreprocess":false}',
          observedDigest: D1,
        }),
      ]),
    );
    expect(planned.ok).toBe(false);
    if (planned.ok) return;
    expect(planned.code).toBe('CROSS_READER_SEMANTIC_GAP');
    expect(planned.replacesPackage).toBe(false);
    expect(effectiveReaders('agentsProjectSkills', ['codex'], [])).toEqual(['antigravity', 'codex', 'grok']);
  });

  it('leaves a direct scanner visible after unbind and rejects absolute names', () => {
    expect(visibilityAfterUnbind({ product: 'codex', root: 'agentsProjectSkills', sharedPackageRemains: true })).toEqual({
      managementState: 'unbound',
      discoveryState: 'expectedVisible',
    });
    expect(nativeEntryIssue('/Users/ximing/.codex')).not.toBeNull();
    expect(nativeEntryIssue('skill')).toBeNull();
  });

  it('compares decimal cursors and asks for a reset when since is ahead or gapped', () => {
    expect(compareDecimal('10', '9')).toBe(1);
    expect(incrementDecimal('9')).toBe('10');
    expect(syncSinceValid('10', '0', '1')).toBe(true);
    expect(syncSinceValid('10', '9', '1')).toBe(true);
    expect(syncSinceValid('9', '10', '1')).toBe(false);
    expect(syncSinceValid('10', '2', '3')).toBe(false);
  });

  it('calls the compiler gate before begin creates an attempt', () => {
    const source = readFileSync(new URL('./deploy.routes.ts', import.meta.url), 'utf8');
    expect(source.indexOf('assertDeploymentExecutable')).toBeGreaterThan(-1);
    expect(source.indexOf('assertDeploymentExecutable')).toBeLessThan(source.indexOf('beginDeployment('));
  });
});

function view(plan: { planDigest: string; ownerSetDigest: string; generations: GenerationSnapshot; localMappingGeneration: string; rootIdentityDigest: string; operations: { outputDigest: string | null }[] }) {
  return {
    planDigest: plan.planDigest,
    ownerSetDigest: plan.ownerSetDigest,
    generations: plan.generations,
    localMappingGeneration: plan.localMappingGeneration,
    rootIdentityDigest: plan.rootIdentityDigest,
    outputDigest: plan.operations[0]?.outputDigest ?? null,
  };
}
