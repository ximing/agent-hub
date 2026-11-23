import { AGENT_PRODUCTS, ASSET_KINDS, type AgentProduct, type AssetKind, type SupportStatus } from '@agent-hub/dto';
import type { DeploymentDecision } from './types.js';

/**
 * Counts from docs/validation/2026-11-22/cli/README.md.
 * This module does not invoke a client.
 */
export const CAPABILITY_EVIDENCE = {
  date: '2026-11-22',
  cells: 92,
  pass: 17,
  fail: 2,
  blocked: 49,
  notRun: 24,
} as const;

const PROFILE_VERSION: Record<AgentProduct, string> = {
  claude: '2.1.330',
  codex: '0.170.0',
  grok: '1.0.92',
  antigravity: '1.5.14',
};

const SUPPORT: Record<AgentProduct, Record<AssetKind, SupportStatus>> = {
  claude: { command: 'native', skill: 'native', prompt: 'native', rule: 'native' },
  codex: { command: 'native_limited', skill: 'native', prompt: 'unsupported', rule: 'unsupported' },
  grok: { command: 'native', skill: 'native', prompt: 'native', rule: 'unsupported' },
  antigravity: { command: 'unknown', skill: 'native', prompt: 'unknown', rule: 'unknown' },
};

/** Discovery-list PASS is not enough to deploy. D-16 stays blocked. */
const RUNTIME_VERIFIED: Record<AgentProduct, Record<AssetKind, boolean>> = {
  claude: { command: false, skill: true, prompt: false, rule: false },
  codex: { command: false, skill: true, prompt: false, rule: false },
  grok: { command: false, skill: true, prompt: false, rule: false },
  antigravity: { command: false, skill: false, prompt: false, rule: false },
};

const SHARED_SKILL =
  'D-16 is BLOCKED on Claude 2.1.330, Codex 0.170.0, Grok 1.0.92, and Antigravity 1.5.14. runtimeVerified on a skill discovery list only means the isolated environment listed the package. The resource file was not opened. The shared .agents/skills layout cannot be deployed.';

const C08 =
  'C-08 FAIL: Claude 2.1.330 and Grok 1.0.92 still list a broken YAML command and do not diagnose it. A broken YAML package is not deployable.';

const NO_LOGIN = 'Isolated environments were not logged in. Model invocation and rule injection have no PASS.';

const REASON: Record<AgentProduct, Record<AssetKind, string>> = {
  claude: {
    command: `Claude Code CLI 2.1.330 command support is native, but runtimeVerified is false (BLOCKED). The disable-model-invocation gate was not proven. ${C08} ${NO_LOGIN}`,
    skill: `Claude Code CLI 2.1.330 skill runtimeVerified is true only for the isolated discovery list. ${SHARED_SKILL}`,
    prompt: `Claude Code CLI 2.1.330 prompt support is native and shares the command entry, but runtimeVerified is false (BLOCKED). Prompt assets produce no agent files. ${NO_LOGIN}`,
    rule: `Claude Code CLI 2.1.330 rules support is native, but runtimeVerified is false (BLOCKED). No path_glob_match and no tool access were observed. ${NO_LOGIN}`,
  },
  codex: {
    command: `Codex CLI 0.170.0 command runtimeVerified is false. Arbitrary /name is unsupported. Preset support is native_limited, but runtimeVerified is false because /presets digit entry was not opened. ${NO_LOGIN}`,
    skill: `Codex CLI 0.170.0 skill runtimeVerified is true only for the isolated discovery list. ${SHARED_SKILL}`,
    prompt: 'Codex CLI 0.170.0 has no prompt deployment. Prompt assets produce no agent files. Preset slots are command entries, not prompt installs.',
    rule: 'Codex CLI 0.170.0 rules support is unsupported and runtimeVerified is false. Do not write AGENTS.md, AGENTS.override.md, or .codex/rules.',
  },
  grok: {
    command: `Grok Build CLI 1.0.92 command support is native, but runtimeVerified is false (BLOCKED). disable-model-invocation was not echoed. ${C08} ${NO_LOGIN}`,
    skill: `Grok Build CLI 1.0.92 skill runtimeVerified is true only for the isolated discovery list. ${SHARED_SKILL}`,
    prompt: 'Grok Build CLI 1.0.92 prompt support is native and shares the command entry, but runtimeVerified is false (BLOCKED). Prompt assets produce no agent files.',
    rule: 'Grok Build CLI 1.0.92 rules support is unsupported and runtimeVerified is false. Startup rule loading is not an access trigger. Do not write .grok/rules, AGENTS.md, or CLAUDE.md.',
  },
  antigravity: {
    command:
      'Antigravity CLI 1.5.14 was not runtime-authenticated. Independent command support is unknown and runtimeVerified is false. Do not generate SKILL.md in place of a command. ' +
      NO_LOGIN,
    skill: `Antigravity CLI 1.5.14 skill support is native from docs only. runtimeVerified is false (BLOCKED). ${SHARED_SKILL}`,
    prompt:
      'Antigravity CLI 1.5.14 prompt support is unknown and runtimeVerified is false. Legacy workflow discovery was not observed. Prompt assets produce no agent files.',
    rule: 'Antigravity CLI 1.5.14 rules support is unknown and runtimeVerified is false. Glob activation was not observed. Do not write GEMINI.md or always, model, or manual rules.',
  },
};

function isProduct(value: string): value is AgentProduct {
  return (AGENT_PRODUCTS as readonly string[]).includes(value);
}

function isAssetKind(value: string): value is AssetKind {
  return (ASSET_KINDS as readonly string[]).includes(value);
}

export function deploymentEnabled(product: string, assetKind: string): DeploymentDecision {
  const productText = typeof product === 'string' ? product : '';
  const kindText = typeof assetKind === 'string' ? assetKind : '';
  if (!isProduct(productText) || !isAssetKind(kindText)) {
    return {
      product: productText,
      assetKind: kindText,
      enabled: false,
      support: 'unknown',
      runtimeVerified: false,
      profileVersion: isProduct(productText) ? PROFILE_VERSION[productText] : null,
      reason: 'Unknown product or asset kind. No profile is deployable.',
    };
  }
  return {
    product: productText,
    assetKind: kindText,
    enabled: false,
    support: SUPPORT[productText][kindText],
    runtimeVerified: RUNTIME_VERIFIED[productText][kindText],
    profileVersion: PROFILE_VERSION[productText],
    reason: REASON[productText][kindText],
  };
}

function listDeployable(): string[] {
  const keys: string[] = [];
  for (const product of AGENT_PRODUCTS) {
    for (const kind of ASSET_KINDS) {
      if (deploymentEnabled(product, kind).enabled) keys.push(`${product}:${kind}`);
    }
  }
  return keys;
}

/** Profiles whose gate is open. The 2026-11-22 evidence leaves this empty. */
export const compilerDeployableProfiles: readonly string[] = Object.freeze(listDeployable());
