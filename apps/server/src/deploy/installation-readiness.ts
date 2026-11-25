import { deploymentEnabled } from '@agent-hub/compiler';
import { NATIVE_SKILL_DIRECTORY_ENTRY, installationReadinessSchema, type InstallationReadiness } from '@agent-hub/dto';

/** Versioned wire readiness, independent of local Agent discovery and user files. */
export function installationReadiness(): InstallationReadiness {
  const nativeSkillTargets = ([
    ['claude', 'user', 'claudeUserSkills'], ['claude', 'project', 'claudeProjectSkills'],
    ['codex', 'user', 'agentsUserSkills'], ['codex', 'project', 'agentsProjectSkills'],
    ['grok', 'user', 'agentsUserSkills'], ['grok', 'project', 'agentsProjectSkills'],
    ['antigravity', 'user', 'antigravityUserSkills'], ['antigravity', 'project', 'agentsProjectSkills'],
  ] as const).map(([product, scope, logicalRoot]) => {
    const gate = deploymentEnabled(product, 'skill');
    return { product, scope, logicalRoot, deploymentEnabled: gate.enabled, profileVersion: gate.profileVersion ?? 'unknown' };
  });
  return installationReadinessSchema.parse({ protocolVersion: 1, adapterVersion: '2026-11-22', exactRevisionCompile: true, nativeSkillEntry: NATIVE_SKILL_DIRECTORY_ENTRY, nativeSkillTargets });
}
