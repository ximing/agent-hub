import { z } from 'zod';
import {
  agentProductResponseSchema,
  agentProductSchema,
  bindingScopeResponseSchema,
  bindingScopeSchema,
  classifyPreserved,
  invocationModeResponseSchema,
  invocationModeSchema,
  matchBaseResponseSchema,
  matchBaseSchema,
  ruleTriggerEventResponseSchema,
  ruleTriggerEventSchema,
} from './enums.js';
import { fail, safeIntegerSchema, sha256HexSchema } from './primitives.js';
import { relativeLogicalPathSchema } from './paths.js';

const CODEX_INPUT_BYTE_LIMIT = 8000;

export function utf8ByteLength(value: string): number {
  let bytes = 0;
  for (const char of value) {
    const code = char.codePointAt(0) ?? 0;
    if (code <= 0x7f) bytes += 1;
    else if (code <= 0x7ff) bytes += 2;
    else if (code <= 0xffff) bytes += 3;
    else bytes += 4;
  }
  return bytes;
}

const posixModeSchema = z.string().regex(/^0[0-7]{3}$/);

function codexPresetObject(strict: boolean) {
  const object = z.object({
    slot: z.number().int().min(0).max(9),
    label: z.string(),
    input: z.string().refine((value) => utf8ByteLength(value) <= CODEX_INPUT_BYTE_LIMIT, {
      message: 'Codex preset input exceeds 8000 UTF-8 bytes',
    }),
  });
  return strict ? object.strict() : object;
}

export const codexPresetRequestSchema = codexPresetObject(true);
export const codexPresetSchema = codexPresetObject(false);
export type CodexPreset = z.infer<typeof codexPresetSchema>;

const commandParameterRequestSchema = z
  .object({
    name: z.string().min(1),
    description: z.string().nullable(),
    required: z.boolean(),
    valueType: z.string().min(1),
  })
  .strict();

const commandParameterSchema = z.object({
  name: z.string().min(1),
  description: z.string().nullable(),
  required: z.boolean(),
  valueType: z.string().min(1),
});

function nativeEntryObject(strict: boolean) {
  const object = z.object({
    claudeCommand: z.boolean(),
    grokCommand: z.boolean(),
    codexPreset: z.boolean(),
  });
  return strict ? object.strict() : object;
}

function rejectCodexParameters(
  value: { codexPreset: unknown; parameters: readonly unknown[]; nativeEntry: { codexPreset: boolean } },
  ctx: z.RefinementCtx,
): void {
  if (value.nativeEntry.codexPreset !== (value.codexPreset !== null)) {
    fail(ctx, 'codexPreset must be present only when nativeEntry.codexPreset is true', ['codexPreset']);
  }
  if (value.codexPreset !== null && value.parameters.length > 0) {
    fail(ctx, 'Codex presets cannot express command parameters', ['parameters']);
  }
}

function commandContentObject(strict: boolean) {
  const object = z.object({
    kind: z.literal('command'),
    callName: z.string().regex(/^[a-z0-9]+(?:-[a-z0-9]+)*$/),
    description: z.string().nullable(),
    argumentHint: z.string().nullable(),
    body: z.string().min(1),
    parameters: z.array(strict ? commandParameterRequestSchema : commandParameterSchema),
    invocation: z.literal('userOnly'),
    disableModelInvocation: z.literal(true),
    nativeEntry: nativeEntryObject(strict),
    codexPreset: (strict ? codexPresetRequestSchema : codexPresetSchema).nullable(),
  });
  const base = strict ? object.strict() : object;
  return base.superRefine((value, ctx) => {
    rejectCodexParameters(value, ctx);
  });
}

export const commandContentRequestSchema = commandContentObject(true);
export const commandContentSchema = commandContentObject(false);
export type CommandContent = z.infer<typeof commandContentSchema>;
export type CommandContentRequest = z.infer<typeof commandContentRequestSchema>;

export const requiredSemanticsRequestSchema = z
  .object({
    invocation: invocationModeSchema,
    toolAuthorization: z.boolean(),
    subAgent: z.boolean(),
    dynamicPreprocess: z.boolean(),
  })
  .strict();

export const requiredSemanticsSchema = z.object({
  invocation: invocationModeResponseSchema,
  toolAuthorization: z.boolean(),
  subAgent: z.boolean(),
  dynamicPreprocess: z.boolean(),
});
export type RequiredSemantics = z.infer<typeof requiredSemanticsSchema>;
export type RequiredSemanticsRequest = z.infer<typeof requiredSemanticsRequestSchema>;

function optionalExtensionObject(strict: boolean) {
  const object = z.object({
    key: z.string().min(1),
    value: z.string().nullable(),
    source: z.string().nullable(),
    unresolved: z.boolean(),
  });
  return strict ? object.strict() : object;
}

function skillFileObject(strict: boolean) {
  const object = z.object({
    relativePath: relativeLogicalPathSchema,
    byteLength: safeIntegerSchema,
    digest: sha256HexSchema,
    mediaType: z.string().min(1),
    executable: z.boolean(),
    text: z.string().nullable(),
  });
  return strict ? object.strict() : object;
}

function hasSkillMarkdown(files: readonly { relativePath: string }[]): boolean {
  return files.some((file) => file.relativePath === 'SKILL.md' || file.relativePath.endsWith('/SKILL.md'));
}

function skillContentObject(strict: boolean) {
  const object = z.object({
    kind: z.literal('skill'),
    description: z.string().min(1),
    requiredSemantics: strict ? requiredSemanticsRequestSchema : requiredSemanticsSchema,
    optionalExtensions: z.array(optionalExtensionObject(strict)),
    files: z.array(skillFileObject(strict)).min(1),
  });
  const base = strict ? object.strict() : object;
  return base.superRefine((value, ctx) => {
    if (!hasSkillMarkdown(value.files)) {
      fail(ctx, 'skill package requires a SKILL.md file', ['files']);
    }
  });
}

export const skillContentRequestSchema = skillContentObject(true);
export const skillContentSchema = skillContentObject(false);
export type SkillContent = z.infer<typeof skillContentSchema>;
export type SkillContentRequest = z.infer<typeof skillContentRequestSchema>;

function promptVariableObject(strict: boolean) {
  const object = z.object({
    name: z.string().regex(/^[A-Za-z_][A-Za-z0-9_]*$/),
    description: z.string().nullable(),
    required: z.boolean(),
  });
  return strict ? object.strict() : object;
}

export const promptContentSchema = z.object({
  kind: z.literal('prompt'),
  description: z.string().nullable(),
  body: z.string().min(1),
  variables: z.array(promptVariableObject(false)),
});
export type PromptContent = z.infer<typeof promptContentSchema>;

function ruleTargetObject(strict: boolean) {
  const object = z.object({
    product: strict ? agentProductSchema : agentProductResponseSchema,
    nativeEntry: z.string().min(1),
  });
  return strict ? object.strict() : object;
}

function perTargetOptionObject(strict: boolean) {
  const object = z.object({
    target: z.string().min(1),
    pathPatterns: z.array(z.string().min(1)).nullable(),
    matchBase: (strict ? matchBaseSchema : matchBaseResponseSchema).nullable(),
    triggerEvents: z.array(strict ? ruleTriggerEventSchema : ruleTriggerEventResponseSchema).nullable(),
    notes: z.string().nullable(),
  });
  return strict ? object.strict() : object;
}

function ruleContentObject(strict: boolean) {
  const object = z.object({
    kind: z.literal('rule'),
    body: z.string().min(1),
    pathPatterns: z.array(z.string().min(1)).min(1),
    matchBase: strict ? matchBaseSchema : matchBaseResponseSchema,
    triggerEvents: z.array(strict ? ruleTriggerEventSchema : ruleTriggerEventResponseSchema).min(1),
    scope: strict ? bindingScopeSchema : bindingScopeResponseSchema,
    targets: z.array(ruleTargetObject(strict)),
    perTargetOptions: z.array(perTargetOptionObject(strict)),
  });
  return strict ? object.strict() : object;
}

export const ruleContentRequestSchema = ruleContentObject(true);
export const ruleContentSchema = ruleContentObject(false);
export type RuleContent = z.infer<typeof ruleContentSchema>;
export type RuleContentRequest = z.infer<typeof ruleContentRequestSchema>;

export type UnknownAssetContent = { kind: string };

export type AssetContent = CommandContent | SkillContent | PromptContent | RuleContent | UnknownAssetContent;

const contentByKind = {
  command: commandContentSchema,
  skill: skillContentSchema,
  prompt: promptContentSchema,
  rule: ruleContentSchema,
} as const;

export const assetContentSchema: z.ZodType<AssetContent, z.ZodTypeDef, unknown> = z.unknown().transform((value, ctx) => {
  const peeled = z.object({ kind: z.string() }).passthrough().safeParse(value);
  if (!peeled.success) {
    fail(ctx, 'asset content requires a string kind');
    return z.NEVER;
  }
  const kind = peeled.data.kind;
  if (!Object.hasOwn(contentByKind, kind)) {
    return { kind };
  }
  const parsed = contentByKind[kind as keyof typeof contentByKind].safeParse(value);
  if (!parsed.success) {
    for (const issue of parsed.error.issues) ctx.addIssue(issue);
    return z.NEVER;
  }
  return parsed.data;
});

export function contentKindRaw(content: AssetContent): string {
  return content.kind;
}

export function knownSelectorAgrees(scope: string, projectId: string | null): string | null {
  const classified = classifyPreserved(scope, ['user', 'project'] as const);
  if ('unknown' in classified) return null;
  if (classified.known === 'project' && projectId === null) return 'project scope requires projectId';
  if (classified.known === 'user' && projectId !== null) return 'user scope requires a null projectId';
  return null;
}
