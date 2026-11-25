import { z } from 'zod';
import { agentProductResponseSchema, bindingScopeResponseSchema, logicalRootResponseSchema } from './enums.js';

export const NATIVE_SKILL_DIRECTORY_ENTRY = 'native-skill-directory' as const;

/** Server compiler evidence only. This never attests to the installed local Agent version. */
export const installationNativeSkillTargetSchema = z.object({
  product: agentProductResponseSchema,
  scope: bindingScopeResponseSchema,
  logicalRoot: logicalRootResponseSchema,
  deploymentEnabled: z.boolean(),
  profileVersion: z.string().min(1),
});
export const installationReadinessSchema = z.object({
  protocolVersion: z.number().int().positive().safe(),
  adapterVersion: z.string().min(1),
  exactRevisionCompile: z.boolean(),
  nativeSkillEntry: z.string().min(1),
  nativeSkillTargets: z.array(installationNativeSkillTargetSchema),
});
export type InstallationNativeSkillTarget = z.infer<typeof installationNativeSkillTargetSchema>;
export type InstallationReadiness = z.infer<typeof installationReadinessSchema>;
