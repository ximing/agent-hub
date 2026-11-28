import {
  AGENT_PRODUCTS,
  ASSET_KINDS,
  additionalSkillAgent,
  type AgentProduct,
  type AssetKind,
  type SupportStatus,
} from '@agent-hub/dto';
import type { DeploymentDecision } from './types.js';

/**
 * Counts from docs/archive/validation/probes/2026-11-24/cli/README.md.
 * This module does not invoke a client.
 */
export const CAPABILITY_EVIDENCE = {
  date: '2026-11-24',
  cells: 92,
  pass: 33,
  fail: 5,
  blocked: 26,
  notRun: 28,
} as const;

const ORIGINAL_PROFILE_VERSION: Record<'claude' | 'codex' | 'grok' | 'antigravity', string> = {
  claude: '2.1.331',
  codex: '0.171.0',
  grok: '1.0.92',
  antigravity: '1.5.16',
};

const ORIGINAL_SUPPORT: Record<'claude' | 'codex' | 'grok' | 'antigravity', Record<AssetKind, SupportStatus>> = {
  claude: { command: 'native', skill: 'native', prompt: 'native', rule: 'native' },
  codex: { command: 'native_limited', skill: 'native', prompt: 'unsupported', rule: 'unsupported' },
  grok: { command: 'native', skill: 'native', prompt: 'native', rule: 'unsupported' },
  antigravity: { command: 'unknown', skill: 'native', prompt: 'unknown', rule: 'unknown' },
};

function isOriginalProduct(product: AgentProduct): product is 'claude' | 'codex' | 'grok' | 'antigravity' {
  return product === 'claude' || product === 'codex' || product === 'grok' || product === 'antigravity';
}

const CLOSED_KINDS: Record<AssetKind, SupportStatus> = {
  command: 'unknown',
  skill: 'native',
  prompt: 'unknown',
  rule: 'unknown',
};

const PROFILE_VERSION: Record<AgentProduct, string> = Object.fromEntries(
  AGENT_PRODUCTS.map((product) => [product, isOriginalProduct(product) ? ORIGINAL_PROFILE_VERSION[product] : 'unverified']),
) as Record<AgentProduct, string>;

const SUPPORT: Record<AgentProduct, Record<AssetKind, SupportStatus>> = Object.fromEntries(
  AGENT_PRODUCTS.map((product) => [product, isOriginalProduct(product) ? ORIGINAL_SUPPORT[product] : CLOSED_KINDS]),
) as Record<AgentProduct, Record<AssetKind, SupportStatus>>;

/** Skill resource reads are verified. Command, prompt, and rule reads are not. */
const RUNTIME_VERIFIED: Record<AgentProduct, Record<AssetKind, boolean>> = Object.fromEntries(
  AGENT_PRODUCTS.map((product) => [
    product,
    {
      command: false,
      skill: isOriginalProduct(product),
      prompt: false,
      rule: false,
    },
  ]),
) as Record<AgentProduct, Record<AssetKind, boolean>>;

const SHARED_SKILL =
  'D-16: shared .agents/skills is open for skill deployment. Codex 0.171.0, Grok 1.0.92, and Antigravity 1.5.16 opened refs/note.txt from a project package. Claude 2.1.331 opened refs/note.txt through a .claude/skills link. Antigravity 1.5.16 also opened refs/note.txt from a folder named only by ~/.gemini/config/skills.json. The Claude link and the Antigravity skills.json entry are local operations, not downloaded files. Commands, prompts, and rules stay closed.';

const C08 =
  'C-08 FAIL: Claude 2.1.331 and Grok 1.0.92 still list a broken YAML command and do not diagnose it. A broken YAML package is not deployable.';

const CLAUDE_NO_LOGIN = 'Claude 2.1.331 isolated auth stayed logged out. Model invocation and rule injection have no PASS.';
const AGY_UNTESTED = 'A logged-in Antigravity 1.5.16 run read one project skill. Commands, prompts, and rules were not exercised on that run.';

const DIRECTORY_SKILL =
  'Skill install writes this client skill directory. The client process was not run for this profile. Commands, prompts, and rules stay on Claude, Codex, Grok, and Antigravity.';

function directoryReason(product: AgentProduct): Record<AssetKind, string> {
  const agent = additionalSkillAgent(product);
  const place =
    agent === undefined
      ? 'its skill directory'
      : agent.userDir === agent.projectDir
        ? agent.userDir
        : `${agent.userDir} and ${agent.projectDir}`;
  return {
    command: DIRECTORY_SKILL,
    skill: `Skill directory is ${place}. ${DIRECTORY_SKILL}`,
    prompt: DIRECTORY_SKILL,
    rule: DIRECTORY_SKILL,
  };
}

const ORIGINAL_REASON = {
  claude: {
    command: `Claude Code CLI 2.1.331 command support is native, but runtimeVerified is false (BLOCKED). The disable-model-invocation gate was not proven. ${C08} ${CLAUDE_NO_LOGIN}`,
    skill: `Claude Code CLI 2.1.331 opened the skill resource through a .claude/skills link. ${SHARED_SKILL}`,
    prompt: `Claude Code CLI 2.1.331 prompt support is native and shares the command entry, but runtimeVerified is false (BLOCKED). Prompt assets produce no agent files. ${CLAUDE_NO_LOGIN}`,
    rule: `Claude Code CLI 2.1.331 rules support is native, but runtimeVerified is false (BLOCKED). No path_glob_match and no tool access were observed. ${CLAUDE_NO_LOGIN}`,
  },
  codex: {
    command:
      'Codex CLI 0.171.0 command runtimeVerified is false. Arbitrary /name is unsupported. Preset support is native_limited, but runtimeVerified is false because /presets digit entry was not opened.',
    skill: `Codex CLI 0.171.0 opened the shared skill resource. ${SHARED_SKILL}`,
    prompt: 'Codex CLI 0.171.0 has no prompt deployment. Prompt assets produce no agent files. Preset slots are command entries, not prompt installs.',
    rule: 'Codex CLI 0.171.0 rules support is unsupported and runtimeVerified is false. The 2026-11-24 run did not inject rule text and did not write AGENTS.md, AGENTS.override.md, or .codex/rules.',
  },
  grok: {
    command: `Grok Build CLI 1.0.92 command support is native, but runtimeVerified is false (BLOCKED). disable-model-invocation was not echoed. ${C08}`,
    skill: `Grok Build CLI 1.0.92 opened the shared skill resource. ${SHARED_SKILL}`,
    prompt: 'Grok Build CLI 1.0.92 prompt support is native and shares the command entry, but runtimeVerified is false (BLOCKED). Prompt assets produce no agent files.',
    rule: 'Grok Build CLI 1.0.92 rules support is unsupported and runtimeVerified is false. On 2026-11-24, path rules were injected as always-applied text before the matching file was read. Do not write .grok/rules, AGENTS.md, or CLAUDE.md.',
  },
  antigravity: {
    command:
      'Antigravity CLI 1.5.16 independent command support is unknown and runtimeVerified is false. Do not generate SKILL.md in place of a command. ' +
      AGY_UNTESTED,
    skill: `Antigravity CLI 1.5.16 opened one project skill resource while logged in. runtimeVerified is true for that read. ${SHARED_SKILL}`,
    prompt:
      'Antigravity CLI 1.5.16 prompt support is unknown and runtimeVerified is false. Legacy workflow discovery was not observed. Prompt assets produce no agent files.',
    rule: 'Antigravity CLI 1.5.16 rules support is unknown and runtimeVerified is false. Glob activation was not observed. Do not write GEMINI.md or always, model, or manual rules.',
  },
};

const REASON: Record<AgentProduct, Record<AssetKind, string>> = {
  ...ORIGINAL_REASON,
  ...Object.fromEntries(
    AGENT_PRODUCTS.filter((product) => !isOriginalProduct(product)).map((product) => [product, directoryReason(product)]),
  ),
} as Record<AgentProduct, Record<AssetKind, string>>;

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
  const support = SUPPORT[productText][kindText];
  const runtimeVerified = RUNTIME_VERIFIED[productText][kindText];
  return {
    product: productText,
    assetKind: kindText,
    enabled: kindText === 'skill' && support === 'native' && (runtimeVerified || additionalSkillAgent(productText) !== undefined),
    support,
    runtimeVerified,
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

/** Runtime-verified skill profiles, plus skill directories adopted without running the client. Commands, prompts, and rules stay closed. */
export const compilerDeployableProfiles: readonly string[] = Object.freeze(listDeployable());
