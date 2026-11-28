import type { AgentProduct, LogicalRoot } from './enums.js';

/** Skill directories added beside Claude, Codex, Grok, and Antigravity. */
export interface AdditionalSkillAgent {
  readonly product: AgentProduct;
  readonly userRoot: LogicalRoot;
  readonly projectRoot: LogicalRoot;
  /** Skill directory relative to the user home. */
  readonly userDir: string;
  /** Skill directory relative to the project. */
  readonly projectDir: string;
  /** Configuration directory relative to the user home. */
  readonly configDir: string;
}

export const ADDITIONAL_SKILL_AGENTS: readonly AdditionalSkillAgent[] = [
  { product: 'cursor', userRoot: 'cursorUserSkills', projectRoot: 'cursorProjectSkills', userDir: '.cursor/skills', projectDir: '.cursor/skills', configDir: '.cursor' },
  { product: 'opencode', userRoot: 'opencodeUserSkills', projectRoot: 'opencodeProjectSkills', userDir: '.config/opencode/skills', projectDir: '.opencode/skills', configDir: '.config/opencode' },
  { product: 'gemini_cli', userRoot: 'geminiCliUserSkills', projectRoot: 'geminiCliProjectSkills', userDir: '.gemini/skills', projectDir: '.gemini/skills', configDir: '.gemini' },
  { product: 'github_copilot', userRoot: 'githubCopilotUserSkills', projectRoot: 'githubCopilotProjectSkills', userDir: '.copilot/skills', projectDir: '.copilot/skills', configDir: '.copilot' },
  { product: 'openclaw', userRoot: 'openclawUserSkills', projectRoot: 'openclawProjectSkills', userDir: '.openclaw/skills', projectDir: '.openclaw/skills', configDir: '.openclaw' },
  { product: 'trae', userRoot: 'traeUserSkills', projectRoot: 'traeProjectSkills', userDir: '.trae/skills', projectDir: '.trae/skills', configDir: '.trae' },
  { product: 'cline', userRoot: 'agentsUserSkills', projectRoot: 'agentsProjectSkills', userDir: '.agents/skills', projectDir: '.agents/skills', configDir: '.cline' },
  { product: 'kimi', userRoot: 'kimiUserSkills', projectRoot: 'kimiProjectSkills', userDir: '.kimi-code/skills', projectDir: '.kimi-code/skills', configDir: '.kimi-code' },
  { product: 'pi', userRoot: 'piUserSkills', projectRoot: 'piProjectSkills', userDir: '.pi/agent/skills', projectDir: '.pi/skills', configDir: '.pi' },
  { product: 'qoder', userRoot: 'qoderUserSkills', projectRoot: 'qoderProjectSkills', userDir: '.qoder/skills', projectDir: '.qoder/skills', configDir: '.qoder' },
  { product: 'trae_cn', userRoot: 'traeCnUserSkills', projectRoot: 'traeCnProjectSkills', userDir: '.trae-cn/skills', projectDir: '.trae-cn/skills', configDir: '.trae-cn' },
  { product: 'zcode', userRoot: 'zcodeUserSkills', projectRoot: 'zcodeProjectSkills', userDir: '.zcode/skills', projectDir: '.zcode/skills', configDir: '.zcode' },
  { product: 'hermes', userRoot: 'hermesUserSkills', projectRoot: 'hermesProjectSkills', userDir: '.hermes/skills', projectDir: '.hermes/skills', configDir: '.hermes' },
  { product: 'workbuddy', userRoot: 'workbuddyUserSkills', projectRoot: 'workbuddyProjectSkills', userDir: '.workbuddy/skills', projectDir: '.workbuddy/skills', configDir: '.workbuddy' },
  { product: 'deepseek_harness', userRoot: 'deepseekHarnessUserSkills', projectRoot: 'deepseekHarnessProjectSkills', userDir: '.dsh/skills', projectDir: '.dsh/skills', configDir: '.dsh' },
  { product: 'catpaw', userRoot: 'catpawUserSkills', projectRoot: 'catpawProjectSkills', userDir: '.catpaw/skills', projectDir: '.catpaw/skills', configDir: '.catpaw' },
];

const byProduct = new Map(ADDITIONAL_SKILL_AGENTS.map((agent) => [agent.product, agent]));

export function additionalSkillAgent(product: string): AdditionalSkillAgent | undefined {
  return byProduct.get(product as AgentProduct);
}

const SHARED_SKILL_ROOTS = new Set<string>(['agentsUserSkills', 'agentsProjectSkills']);

/** Exclusive skill roots for the added clients. Shared `.agents/skills` stays with the original readers. */
export function isAdditionalSkillRoot(root: string): boolean {
  if (SHARED_SKILL_ROOTS.has(root)) return false;
  return ADDITIONAL_SKILL_AGENTS.some((agent) => agent.userRoot === root || agent.projectRoot === root);
}
