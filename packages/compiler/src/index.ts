import { deploymentEnabled } from './gate.js';
import type { CompileRequest, CompileResult, Diagnostic } from './types.js';

export { CAPABILITY_EVIDENCE, compilerDeployableProfiles, deploymentEnabled } from './gate.js';
export { compileFixture } from './shape.js';
export type { CompiledFile, CompileRequest, CompileResult, DeploymentDecision, Diagnostic } from './types.js';

const ADAPTER_VERSION = '2026-11-22' as const;

/**
 * Deployment entry. The fixture shaper is intentionally not called.
 * Closed, unsupported, and unknown profiles produce an empty tree.
 */
export function compileForDeployment(request: CompileRequest): CompileResult {
  const decision = deploymentEnabled(request.product, request.assetKind);
  const diagnostics: Diagnostic[] = [];
  if (!decision.enabled) {
    diagnostics.push({
      code: 'PRECONDITION_FAILED',
      support: decision.support,
      message: `${decision.reason} Deployment is disabled. No file tree is produced.`,
    });
  }
  if (decision.support === 'unsupported') {
    diagnostics.push({
      code: 'UNSUPPORTED',
      support: 'unsupported',
      message: unsupportedDeploymentMessage(decision.product, decision.assetKind),
    });
  } else if (decision.support === 'unknown') {
    diagnostics.push({
      code: 'PRECONDITION_FAILED',
      support: 'unknown',
      message: unknownDeploymentMessage(decision.product, decision.assetKind),
    });
  }
  if (diagnostics.length === 0) {
    diagnostics.push({
      code: 'PRECONDITION_FAILED',
      support: decision.support,
      message: 'No deployable profile is open. Fixture bytes are not a deployment.',
    });
  }
  return {
    purpose: 'deployment',
    adapterVersion: ADAPTER_VERSION,
    gateEnabled: decision.enabled,
    deployable: false,
    files: [],
    diagnostics,
  };
}

function unsupportedDeploymentMessage(product: string, assetKind: string): string {
  if (assetKind === 'rule' && product === 'codex') {
    return 'Unsupported profile. Not writing AGENTS.md, AGENTS.override.md, or .codex/rules.';
  }
  if (assetKind === 'rule' && product === 'grok') {
    return 'Unsupported profile. Not writing .grok/rules, AGENTS.md, or CLAUDE.md.';
  }
  if (assetKind === 'command' && product === 'codex') {
    return 'Unsupported profile. Not writing an arbitrary /name command or a SKILL.md substitute.';
  }
  if (assetKind === 'prompt') return 'Unsupported profile. Prompt assets produce no agent files.';
  return 'Unsupported profile. No substitute file is generated.';
}

function unknownDeploymentMessage(product: string, assetKind: string): string {
  if (product === 'antigravity' && assetKind === 'command') {
    return 'Unknown profile. Not generating SKILL.md in place of an Antigravity command.';
  }
  if (assetKind === 'rule') return 'Unknown profile. Not writing GEMINI.md, CLAUDE.md, AGENTS.md, or always, model, or manual rules.';
  if (assetKind === 'prompt') return 'Unknown profile. Prompt assets produce no agent files.';
  return 'Unknown profile. No file is generated.';
}
