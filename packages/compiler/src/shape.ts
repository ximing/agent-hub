import {
  additionalSkillAgent,
  relativeLogicalPathIssue,
  utf8ByteLength,
  type LogicalRoot,
  type SupportStatus,
} from '@agent-hub/dto';
import { deploymentEnabled } from './gate.js';
import { sha256Utf8 } from './hash.js';
import type { CompiledFile, CompileRequest, CompileResult, Diagnostic } from './types.js';
import { parseFrontmatterDocument, parseSkillFrontmatterDocument, quoteYamlString, type YamlValue } from './yaml.js';

const ADAPTER_VERSION = '2026-11-22' as const;
const SLUG = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const CLAUDE_CALL = /^[a-z0-9]+(?:-[a-z0-9]+)*(?::[a-z0-9]+(?:-[a-z0-9]+)*)?$/;
const CODEX_INPUT_LIMIT = 8000;
const DIGEST = /^[0-9a-f]{64}$/;
const TRIGGERS = new Set(['read', 'write', 'edit', 'singleFileBash']);
const FORBIDDEN_MODE = new Set(['always', 'manual', 'model', 'alwaysApply', 'always_on', 'model_decision']);
const MODE_KEYS = ['always', 'manual', 'model', 'alwaysApply', 'always_on', 'model_decision', 'activation', 'trigger'] as const;
const INSTRUCTION_BASENAMES = new Set(['AGENTS.md', 'AGENTS.override.md', 'CLAUDE.md', 'CLAUDE.local.md', 'GEMINI.md']);

export function compileFixture(request: CompileRequest): CompileResult {
  const decision = deploymentEnabled(request.product, request.assetKind);
  const built = compileShape(request, decision.support);
  if (!built.ok) return result(request, built.diagnostics);
  const guarded = guardFiles(built.files, request.assetKind);
  if (!guarded.ok) return result(request, [guarded.diagnostic]);
  return result(request, [], guarded.files);
}

export function compileShape(
  request: CompileRequest,
  support: SupportStatus,
): { ok: true; files: readonly CompiledFile[] } | { ok: false; diagnostics: readonly Diagnostic[] } {
  if (request.assetKind === 'prompt') {
    return fail(support, 'UNSUPPORTED', 'Prompt assets produce no agent files. Copy is not installation.');
  }
  const scope = request.scope === 'user' || request.scope === 'project' ? request.scope : null;
  if (scope === null) return fail(support, 'VALIDATION', 'Scope must be user or project. No file is emitted.');
  if (!SLUG.test(request.slug)) return fail(support, 'VALIDATION', 'Slug must be a lowercase hyphenated name. No file is emitted.');
  const content = asRecord(request.content);
  if (content === null || content.kind !== request.assetKind) {
    return fail(support, 'VALIDATION', 'Content kind does not match the requested asset. No file is emitted.');
  }
  if (request.assetKind === 'command') return compileCommand(request.product, scope, content, support);
  if (request.assetKind === 'rule') return compileRule(request.product, scope, request.slug, content, support);
  if (request.assetKind === 'skill') return compileSkill(request.product, scope, request.slug, content, support);
  return fail('unknown', 'PRECONDITION_FAILED', 'Unknown asset kind. No file is emitted.');
}

function compileCommand(
  product: string,
  scope: 'user' | 'project',
  content: Record<string, unknown>,
  support: SupportStatus,
): { ok: true; files: readonly CompiledFile[] } | { ok: false; diagnostics: readonly Diagnostic[] } {
  if (content.invocation !== 'userOnly' || content.disableModelInvocation !== true) {
    return fail(
      support,
      'VALIDATION',
      'Command invocation must be userOnly and disable-model-invocation must be boolean true. No file is emitted.',
    );
  }
  const native = asRecord(content.nativeEntry);
  if (
    native === null ||
    typeof native.claudeCommand !== 'boolean' ||
    typeof native.grokCommand !== 'boolean' ||
    typeof native.codexPreset !== 'boolean'
  ) {
    return fail(support, 'VALIDATION', 'Command nativeEntry is incomplete. No file is emitted.');
  }
  if (!Array.isArray(content.parameters)) {
    return fail(support, 'VALIDATION', 'Command parameters must be an array. No file is emitted.');
  }
  if (product === 'antigravity') {
    return fail(
      'unknown',
      'PRECONDITION_FAILED',
      'Antigravity independent command support is unknown. Not generating SKILL.md or a workflow.',
    );
  }
  if (product === 'codex') return compileCodexCommand(scope, content, native.codexPreset, support);
  if (product !== 'claude' && product !== 'grok') {
    return fail('unknown', 'PRECONDITION_FAILED', 'Unknown command product. No file is emitted.');
  }
  const selected = product === 'claude' ? native.claudeCommand : native.grokCommand;
  if (!selected) return fail(support, 'VALIDATION', 'The native command entry is not selected. No file is emitted.');
  if (typeof content.body !== 'string' || content.body.length === 0) {
    return fail(support, 'VALIDATION', 'Command body must be a non-empty string. No file is emitted.');
  }
  if (typeof content.callName !== 'string') return fail(support, 'VALIDATION', 'Command callName is missing. No file is emitted.');
  const description = readNullableString(content, 'description');
  const argumentHint = readNullableString(content, 'argumentHint');
  if (!description.ok || !argumentHint.ok) {
    return fail(support, 'VALIDATION', 'Command description or argument hint is not a string. No file is emitted.');
  }
  if (product === 'grok') {
    if (!SLUG.test(content.callName)) {
      return fail(
        support,
        'UNSUPPORTED',
        'Grok commands are flat filenames and do not use a Claude subdirectory colon namespace. No file is emitted.',
      );
    }
  } else if (!CLAUDE_CALL.test(content.callName)) {
    return fail(support, 'VALIDATION', 'Claude command name is not a flat slug or a single colon namespace. No file is emitted.');
  }
  const quoted = commandFrontmatter(description.value, argumentHint.value);
  if (!quoted.ok) return fail(support, 'VALIDATION', `${quoted.error} No file is emitted.`);
  const text = `---\n${quoted.value}---\n\n${content.body}`;
  const parsed = parseFrontmatterDocument(text);
  if (!parsed.ok || parsed.value.values['disable-model-invocation'] !== true || parsed.value.values['user-invocable'] !== true) {
    return fail(support, 'VALIDATION', 'Generated command YAML is not legal. Broken YAML is not emitted.');
  }
  const relativePath = product === 'grok' ? `${content.callName}.md` : claudeCommandRelative(content.callName);
  const logicalRoot = commandRoot(product, scope);
  const packagePath = commandPackagePath(product, scope, relativePath);
  return { ok: true, files: [markdownFile(logicalRoot, relativePath, packagePath, text)] };
}

function compileCodexCommand(
  scope: 'user' | 'project',
  content: Record<string, unknown>,
  presetSelected: boolean,
  support: SupportStatus,
): { ok: true; files: readonly CompiledFile[] } | { ok: false; diagnostics: readonly Diagnostic[] } {
  if (!presetSelected || content.codexPreset === null) {
    return fail(
      'unsupported',
      'UNSUPPORTED',
      'Codex arbitrary /name commands are unsupported. Not generating a command file or SKILL.md.',
    );
  }
  const preset = asRecord(content.codexPreset);
  if (preset === null) return fail(support, 'VALIDATION', 'Codex preset must be an object when selected. No file is emitted.');
  const diagnostics: Diagnostic[] = [];
  const slot = preset.slot;
  if (typeof slot !== 'number' || !Number.isInteger(slot) || Object.is(slot, -0) || slot < 0 || slot > 9) {
    diagnostics.push(diagnostic(support, 'VALIDATION', 'Codex preset slot must be an explicit integer 0-9. No file is emitted.'));
  }
  if (typeof preset.input !== 'string' || preset.input.length === 0) {
    diagnostics.push(diagnostic(support, 'VALIDATION', 'Codex preset input must be a non-empty string. No file is emitted.'));
  } else {
    if (utf8ByteLength(preset.input) > CODEX_INPUT_LIMIT) {
      diagnostics.push(diagnostic(support, 'VALIDATION', 'Codex preset input exceeds 8000 UTF-8 bytes. No file is emitted.'));
    }
    if (preset.input.startsWith('!')) {
      diagnostics.push(diagnostic(support, 'VALIDATION', 'Codex preset input must not start with !. No file is emitted.'));
    }
  }
  const label = readPresetLabel(preset);
  if (!label.ok) diagnostics.push(diagnostic(support, 'VALIDATION', 'Codex preset label must be a string. No file is emitted.'));
  if (content.parameters instanceof Array && content.parameters.length > 0) {
    diagnostics.push(diagnostic(support, 'VALIDATION', 'Codex presets cannot express command parameters. No file is emitted.'));
  }
  if (diagnostics.length > 0 || typeof slot !== 'number' || typeof preset.input !== 'string' || !label.ok) {
    return { ok: false, diagnostics };
  }
  const logicalRoot = scope === 'project' ? 'codexProjectPresetSlot' : 'codexUserPresetSlot';
  const text = presetFragment(slot, preset.input, label.value);
  return {
    ok: true,
    files: [
      {
        nodeKind: 'file',
        logicalRoot,
        relativePath: String(slot),
        packagePath: `${logicalRoot}/${slot}`,
        mediaType: 'application/vnd.agent-hub.codex-preset-fragment+json',
        executable: false,
        byteLength: utf8ByteLength(text),
        text,
      },
    ],
  };
}

function compileRule(
  product: string,
  scope: 'user' | 'project',
  slug: string,
  content: Record<string, unknown>,
  support: SupportStatus,
): { ok: true; files: readonly CompiledFile[] } | { ok: false; diagnostics: readonly Diagnostic[] } {
  const mode = forbiddenMode(content);
  if (mode !== null) {
    return fail(
      'unsupported',
      'UNSUPPORTED_RULE_TRIGGER',
      `Rule mode ${mode} is not deployable. Not writing always, model, or manual output.`,
    );
  }
  if (product === 'codex') {
    return fail(
      'unsupported',
      'UNSUPPORTED',
      'Codex has no access-triggered rules. Not writing AGENTS.md, AGENTS.override.md, or .codex/rules.',
    );
  }
  if (product === 'grok') {
    return fail(
      'unsupported',
      'UNSUPPORTED',
      'Grok has no access-triggered rules. Not writing .grok/rules, AGENTS.md, or CLAUDE.md.',
    );
  }
  if (product === 'antigravity') {
    return fail(
      'unknown',
      'PRECONDITION_FAILED',
      'Antigravity rule support is unknown. Not writing GEMINI.md or always, model, or manual rules.',
    );
  }
  if (product !== 'claude') return fail('unknown', 'PRECONDITION_FAILED', 'Unknown rule product. No file is emitted.');
  if (Object.prototype.hasOwnProperty.call(content, 'scope') && content.scope !== scope) {
    return fail(support, 'VALIDATION', 'Rule scope does not match the compile scope. No file is emitted.');
  }
  if (!knownTriggers(content.triggerEvents)) {
    return fail(support, 'UNSUPPORTED_RULE_TRIGGER', 'Rule trigger events are missing or unsupported. Not downgrading to always-load.');
  }
  if (
    Object.prototype.hasOwnProperty.call(content, 'matchBase') &&
    content.matchBase !== 'project' &&
    content.matchBase !== 'sessionPrimaryCwd'
  ) {
    return fail(support, 'VALIDATION', 'Rule matchBase is not project or sessionPrimaryCwd. No file is emitted.');
  }
  if (typeof content.body !== 'string' || content.body.length === 0) {
    return fail(support, 'VALIDATION', 'Rule body must be a non-empty string. No file is emitted.');
  }
  const patterns = rulePatterns(content, product);
  if (!patterns.ok) {
    return fail(
      support,
      'UNSUPPORTED_RULE_TRIGGER',
      'Claude rules require a non-empty paths list. Not downgrading to always, model, or manual loading.',
    );
  }
  const lines: string[] = ['paths:\n'];
  for (const pattern of patterns.value) {
    const quoted = quoteYamlString(pattern);
    if (!quoted.ok) return fail(support, 'VALIDATION', `${quoted.error} No file is emitted.`);
    lines.push(`  - ${quoted.value}\n`);
  }
  const text = `---\n${lines.join('')}---\n\n${content.body}`;
  const parsed = parseFrontmatterDocument(text);
  if (!parsed.ok || !sameStrings(parsed.value.values.paths, patterns.value) || Object.keys(parsed.value.values).length !== 1) {
    return fail(support, 'VALIDATION', 'Generated rule YAML is not a non-empty paths document. No file is emitted.');
  }
  const relativePath = `agent-hub/${slug}.md`;
  const logicalRoot = scope === 'project' ? 'claudeProjectRules' : 'claudeUserRules';
  const packagePath = scope === 'project' ? `.claude/rules/${relativePath}` : `rules/${relativePath}`;
  return { ok: true, files: [markdownFile(logicalRoot, relativePath, packagePath, text)] };
}

function skillDestination(product: string, scope: 'user' | 'project'): { logicalRoot: LogicalRoot; packagePrefix: string } | null {
  if (product === 'claude' || product === 'grok' || product === 'codex' || product === 'antigravity') {
    return {
      logicalRoot: scope === 'project' ? 'agentsProjectSkills' : 'agentsUserSkills',
      packagePrefix: '.agents/skills',
    };
  }
  const agent = additionalSkillAgent(product);
  if (agent === undefined) return null;
  return {
    logicalRoot: scope === 'project' ? agent.projectRoot : agent.userRoot,
    packagePrefix: scope === 'project' ? agent.projectDir : agent.userDir,
  };
}

function compileSkill(
  product: string,
  scope: 'user' | 'project',
  slug: string,
  content: Record<string, unknown>,
  support: SupportStatus,
): { ok: true; files: readonly CompiledFile[] } | { ok: false; diagnostics: readonly Diagnostic[] } {
  const destination = skillDestination(product, scope);
  if (destination === null) {
    return fail('unknown', 'PRECONDITION_FAILED', 'Unknown skill product. No file is emitted.');
  }
  if (!Array.isArray(content.files) || content.files.length === 0) {
    return fail(support, 'VALIDATION', 'Skill package needs files. No file is emitted.');
  }
  const seen = new Set<string>();
  const pending: Array<{ relativePath: string; text: string; mediaType: string; executable: boolean }> = [];
  let skillMarkdown = false;
  for (const entry of content.files) {
    const file = readSkillFile(entry);
    if (!file.ok) return fail(support, 'VALIDATION', `${file.error} No file is emitted.`);
    if (seen.has(file.relativePath)) return fail(support, 'VALIDATION', 'Skill package repeats a path. No file is emitted.');
    seen.add(file.relativePath);
    if (file.relativePath === 'SKILL.md') skillMarkdown = true;
    pending.push(file);
  }
  if (!skillMarkdown) return fail(support, 'VALIDATION', 'Skill package requires SKILL.md at the package root. No file is emitted.');
  pending.sort((left, right) => (left.relativePath < right.relativePath ? -1 : left.relativePath > right.relativePath ? 1 : 0));
  const skill = pending.find((file) => file.relativePath === 'SKILL.md');
  if (skill === undefined) return fail(support, 'VALIDATION', 'Skill package requires SKILL.md. No file is emitted.');
  const frontmatter = parseSkillFrontmatterDocument(skill.text);
  if (!frontmatter.ok) {
    return fail(support, 'VALIDATION', 'SKILL.md YAML is not legal. Broken YAML is not emitted. C-08 listing it is not deployment.');
  }
  if (frontmatter.value.values.name !== slug || typeof frontmatter.value.values.description !== 'string' || frontmatter.value.values.description.length === 0) {
    return fail(support, 'VALIDATION', 'SKILL.md name must match the slug and description must be a non-empty string. No file is emitted.');
  }
  const invocation = frontmatter.value.values['disable-model-invocation'];
  if (invocation !== undefined && typeof invocation !== 'boolean') {
    return fail(support, 'VALIDATION', 'SKILL.md disable-model-invocation must be a YAML boolean when present. No file is emitted.');
  }
  const files: CompiledFile[] = pending.map((file) => ({
    nodeKind: 'file' as const,
    logicalRoot: destination.logicalRoot,
    relativePath: `${slug}/${file.relativePath}`,
    packagePath: `${destination.packagePrefix}/${slug}/${file.relativePath}`,
    mediaType: file.mediaType,
    executable: file.executable,
    byteLength: utf8ByteLength(file.text),
    text: file.text,
  }));
  return { ok: true, files };
}

function commandFrontmatter(description: string | null, argumentHint: string | null): { ok: true; value: string } | { ok: false; error: string } {
  let inner = '';
  if (description !== null) {
    const quoted = quoteYamlString(description);
    if (!quoted.ok) return quoted;
    inner += `description: ${quoted.value}\n`;
  }
  if (argumentHint !== null) {
    const quoted = quoteYamlString(argumentHint);
    if (!quoted.ok) return quoted;
    inner += `argument-hint: ${quoted.value}\n`;
  }
  inner += 'user-invocable: true\n';
  inner += 'disable-model-invocation: true\n';
  return { ok: true, value: inner };
}

function claudeCommandRelative(callName: string): string {
  return `${callName.replace(':', '/')}.md`;
}

function commandRoot(product: 'claude' | 'grok', scope: 'user' | 'project'): LogicalRoot {
  if (product === 'claude') return scope === 'project' ? 'claudeProjectCommands' : 'claudeUserCommands';
  return scope === 'project' ? 'grokProjectCommands' : 'grokUserCommands';
}

function commandPackagePath(product: 'claude' | 'grok', scope: 'user' | 'project', relativePath: string): string {
  if (scope === 'user') return `commands/${relativePath}`;
  const directory = product === 'claude' ? '.claude/commands' : '.grok/commands';
  return `${directory}/${relativePath}`;
}

function presetFragment(slot: number, input: string, label: string): string {
  return (
    '{\n' +
    '  "format": "agent-hub.codex-preset-fragment",\n' +
    '  "replacesConfigToml": false,\n' +
    '  "keys": {\n' +
    `    "tui.presets.${slot}.input": ${JSON.stringify(input)},\n` +
    `    "tui.presets.${slot}.label": ${JSON.stringify(label)}\n` +
    '  }\n' +
    '}\n'
  );
}

function markdownFile(logicalRoot: LogicalRoot, relativePath: string, packagePath: string, text: string): CompiledFile {
  return {
    nodeKind: 'file',
    logicalRoot,
    relativePath,
    packagePath,
    mediaType: 'text/markdown',
    executable: false,
    byteLength: utf8ByteLength(text),
    text,
  };
}

function rulePatterns(
  content: Record<string, unknown>,
  product: string,
): { ok: true; value: readonly string[] } | { ok: false } {
  let source: unknown = content.pathPatterns;
  if (Array.isArray(content.perTargetOptions)) {
    for (const option of content.perTargetOptions) {
      const record = asRecord(option);
      if (record === null || record.target !== product || !Object.prototype.hasOwnProperty.call(record, 'pathPatterns')) continue;
      if (record.pathPatterns !== null) source = record.pathPatterns;
    }
  }
  if (!Array.isArray(source) || source.length === 0) return { ok: false };
  const patterns: string[] = [];
  for (const pattern of source) {
    if (typeof pattern !== 'string' || pattern.length === 0) return { ok: false };
    patterns.push(pattern);
  }
  return { ok: true, value: patterns };
}

function knownTriggers(value: unknown): boolean {
  if (!Array.isArray(value) || value.length === 0) return false;
  return value.every((item) => typeof item === 'string' && TRIGGERS.has(item));
}

function forbiddenMode(content: Record<string, unknown>): string | null {
  for (const key of MODE_KEYS) {
    if (Object.prototype.hasOwnProperty.call(content, key)) return key;
  }
  if (!Array.isArray(content.targets)) return null;
  for (const target of content.targets) {
    const record = asRecord(target);
    if (record !== null && typeof record.nativeEntry === 'string' && FORBIDDEN_MODE.has(record.nativeEntry)) {
      return record.nativeEntry;
    }
  }
  return null;
}

function readSkillFile(
  value: unknown,
): { ok: true; relativePath: string; text: string; mediaType: string; executable: boolean } | { ok: false; error: string } {
  const record = asRecord(value);
  if (record === null) return { ok: false, error: 'Skill file is not an object' };
  if (typeof record.relativePath !== 'string' || relativeLogicalPathIssue(record.relativePath) !== null) {
    return { ok: false, error: 'Skill file path is not a safe relative path' };
  }
  if (typeof record.text !== 'string' || record.text.includes('\0')) return { ok: false, error: 'Skill file text is missing' };
  if (typeof record.mediaType !== 'string' || record.mediaType.length === 0) {
    return { ok: false, error: 'Skill file mediaType is missing' };
  }
  if (typeof record.executable !== 'boolean') return { ok: false, error: 'Skill file executable flag is missing' };
  if (typeof record.byteLength !== 'number' || record.byteLength !== utf8ByteLength(record.text)) {
    return { ok: false, error: 'Skill file byteLength does not match text' };
  }
  if (typeof record.digest !== 'string' || !DIGEST.test(record.digest) || record.digest !== sha256Utf8(record.text)) {
    return { ok: false, error: 'Skill file digest does not match text' };
  }
  return {
    ok: true,
    relativePath: record.relativePath,
    text: record.text,
    mediaType: record.mediaType,
    executable: record.executable,
  };
}

export function guardFiles(
  files: readonly CompiledFile[],
  assetKind: string,
): { ok: true; files: readonly CompiledFile[] } | { ok: false; diagnostic: Diagnostic } {
  for (const file of files) {
    const path = file.packagePath;
    if (path.startsWith('/') || path.includes('\\') || path.includes('\0') || path.split('/').includes('..')) {
      return { ok: false, diagnostic: diagnostic('unsupported', 'VALIDATION', 'Refusing an unsafe compiler path.') };
    }
    if (path.endsWith('config.toml') || path.endsWith('skills.json') || path.includes('.claude/skills/')) {
      return {
        ok: false,
        diagnostic: diagnostic('unsupported', 'VALIDATION', 'config.toml, skills.json, and Claude skill links are not compiler outputs.'),
      };
    }
    const base = path.slice(path.lastIndexOf('/') + 1);
    if (assetKind !== 'skill' && INSTRUCTION_BASENAMES.has(base)) {
      return { ok: false, diagnostic: diagnostic('unsupported', 'UNSUPPORTED', 'Refusing a startup-instruction substitute.') };
    }
    if (assetKind !== 'skill' && (base === 'SKILL.md' || path.includes('/skills/'))) {
      return { ok: false, diagnostic: diagnostic('unsupported', 'VALIDATION', 'Refusing a SKILL.md substitute for this asset.') };
    }
  }
  return { ok: true, files };
}

function result(request: CompileRequest, diagnostics: readonly Diagnostic[], files: readonly CompiledFile[] = []): CompileResult {
  return {
    purpose: 'fixture-shape',
    adapterVersion: ADAPTER_VERSION,
    gateEnabled: deploymentEnabled(request.product, request.assetKind).enabled,
    deployable: false,
    files: diagnostics.length === 0 ? files : [],
    diagnostics,
  };
}

function fail(
  support: SupportStatus,
  code: Diagnostic['code'],
  message: string,
): { ok: false; diagnostics: readonly Diagnostic[] } {
  return { ok: false, diagnostics: [diagnostic(support, code, message)] };
}

function diagnostic(support: SupportStatus, code: Diagnostic['code'], message: string): Diagnostic {
  return { code, support, message };
}

function asRecord(value: unknown): Record<string, unknown> | null {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return null;
  return value as Record<string, unknown>;
}

function readNullableString(
  record: Record<string, unknown>,
  key: string,
): { ok: true; value: string | null } | { ok: false } {
  if (!Object.prototype.hasOwnProperty.call(record, key)) return { ok: true, value: null };
  const value = record[key];
  if (value === null) return { ok: true, value: null };
  if (typeof value === 'string') return { ok: true, value };
  return { ok: false };
}

function readPresetLabel(preset: Record<string, unknown>): { ok: true; value: string } | { ok: false } {
  if (!Object.prototype.hasOwnProperty.call(preset, 'label') || preset.label === null) return { ok: true, value: '' };
  if (typeof preset.label === 'string') return { ok: true, value: preset.label };
  return { ok: false };
}

function sameStrings(value: YamlValue | undefined, expected: readonly string[]): boolean {
  if (!Array.isArray(value) || value.length !== expected.length) return false;
  return value.every((item, index) => item === expected[index]);
}
