import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { utf8ByteLength } from '@agent-hub/dto';
import { describe, expect, it } from 'vitest';
import {
  CAPABILITY_EVIDENCE,
  compileFixture,
  compileForDeployment,
  compilerDeployableProfiles,
  deploymentEnabled,
  type CompileRequest,
  type CompileResult,
  type CompiledFile,
} from './index.js';
import { sha256Utf8 } from './hash.js';
import { parseFrontmatterDocument } from './yaml.js';

const products = ['claude', 'grok', 'codex', 'antigravity'] as const;
const kinds = ['command', 'skill', 'prompt', 'rule'] as const;
const goldenDir = join(dirname(fileURLToPath(import.meta.url)), '../fixtures/golden');

function golden(name: string): string {
  return readFileSync(join(goldenDir, name), 'utf8');
}

function twice(request: CompileRequest): CompileResult {
  const first = compileFixture(request);
  expect(compileFixture(request)).toEqual(first);
  return first;
}

function onlyFile(result: CompileResult): CompiledFile {
  expect(result.diagnostics).toEqual([]);
  expect(result.files).toHaveLength(1);
  const file = result.files[0];
  if (file === undefined) throw new Error('missing compiled file');
  expect(file.nodeKind).toBe('file');
  return file;
}

function assertGolden(file: CompiledFile, name: string): void {
  const expected = golden(name);
  expect(file.text).toBe(expected);
  expect(sha256Utf8(file.text)).toBe(sha256Utf8(expected));
  expect(file.byteLength).toBe(utf8ByteLength(expected));
}

function commandRequest(product: string, scope = 'project', content: Record<string, unknown> = {}): CompileRequest {
  return {
    product,
    assetKind: 'command',
    scope,
    slug: 'ah-review',
    content: {
      kind: 'command',
      callName: 'ah-review',
      description: 'Review the change',
      argumentHint: '[path]',
      body: 'Review the selected change.\n',
      parameters: [],
      invocation: 'userOnly',
      disableModelInvocation: true,
      nativeEntry: {
        claudeCommand: product === 'claude',
        grokCommand: product === 'grok',
        codexPreset: false,
      },
      codexPreset: null,
      ...content,
    },
  };
}

function ruleRequest(product: string, content: Record<string, unknown> = {}): CompileRequest {
  return {
    product,
    assetKind: 'rule',
    scope: 'project',
    slug: 'ah-review',
    content: {
      kind: 'rule',
      body: 'Prefer small patches.\n',
      pathPatterns: ['src/**/*.ts', 'src/**/*.tsx'],
      matchBase: 'project',
      triggerEvents: ['read', 'write'],
      scope: 'project',
      targets: [{ product, nativeEntry: 'paths' }],
      perTargetOptions: [],
      ...content,
    },
  };
}

function skillFiles(): Array<Record<string, unknown>> {
  const entries = [
    { relativePath: 'refs/note.txt', mediaType: 'text/plain', executable: false },
    { relativePath: 'scripts/run.sh', mediaType: 'text/x-shellscript', executable: true },
    { relativePath: 'SKILL.md', mediaType: 'text/markdown', executable: false },
  ];
  return entries.map((entry) => {
    const text = golden(`skill/${entry.relativePath}`);
    return {
      ...entry,
      text,
      byteLength: utf8ByteLength(text),
      digest: createHash('sha256').update(text, 'utf8').digest('hex'),
    };
  });
}

function skillRequest(product: string, files: unknown = skillFiles()): CompileRequest {
  return {
    product,
    assetKind: 'skill',
    scope: 'project',
    slug: 'ah-review',
    content: {
      kind: 'skill',
      description: 'Review helper',
      requiredSemantics: { invocation: 'userOnly', toolAuthorization: false, subAgent: false, dynamicPreprocess: false },
      optionalExtensions: [],
      files,
    },
  };
}

describe('capability gate', () => {
  it('keeps every product and asset kind closed', () => {
    expect(CAPABILITY_EVIDENCE.pass + CAPABILITY_EVIDENCE.fail + CAPABILITY_EVIDENCE.blocked + CAPABILITY_EVIDENCE.notRun).toBe(
      CAPABILITY_EVIDENCE.cells,
    );
    expect(CAPABILITY_EVIDENCE).toEqual({ date: '2026-11-22', cells: 92, pass: 17, fail: 2, blocked: 49, notRun: 24 });
    const open: string[] = [];
    for (const product of products) {
      for (const kind of kinds) {
        const decision = deploymentEnabled(product, kind);
        expect(decision.enabled).toBe(false);
        expect(decision.reason.length).toBeGreaterThan(0);
        if (decision.enabled) open.push(`${product}:${kind}`);
      }
    }
    expect(open).toEqual([]);
    expect(compilerDeployableProfiles).toEqual([]);
  });

  it('does not treat discovery runtimeVerified as deployment', () => {
    for (const product of ['claude', 'codex', 'grok'] as const) {
      const decision = deploymentEnabled(product, 'skill');
      expect(decision.runtimeVerified).toBe(true);
      expect(decision.enabled).toBe(false);
      expect(decision.reason).toContain('D-16');
      expect(decision.reason).toContain('resource file was not opened');
    }
    expect(deploymentEnabled('antigravity', 'skill').runtimeVerified).toBe(false);
    expect(deploymentEnabled('codex', 'command').runtimeVerified).toBe(false);
    expect(deploymentEnabled('codex', 'rule').runtimeVerified).toBe(false);
    expect(deploymentEnabled('claude', 'command').reason).toContain('C-08');
    expect(deploymentEnabled('grok', 'command').reason).toContain('C-08');
    for (const kind of kinds) {
      expect(deploymentEnabled('antigravity', kind).runtimeVerified).toBe(false);
      expect(deploymentEnabled('antigravity', kind).enabled).toBe(false);
    }
  });

  it('keeps documented support separate from the closed gate', () => {
    expect(deploymentEnabled('claude', 'command').support).toBe('native');
    expect(deploymentEnabled('codex', 'command').support).toBe('native_limited');
    expect(deploymentEnabled('codex', 'rule').support).toBe('unsupported');
    expect(deploymentEnabled('grok', 'rule').support).toBe('unsupported');
    expect(deploymentEnabled('antigravity', 'command').support).toBe('unknown');
    expect(deploymentEnabled('antigravity', 'rule').support).toBe('unknown');
    expect(deploymentEnabled('codex', 'prompt').support).toBe('unsupported');
    expect(deploymentEnabled('cursor', 'command')).toMatchObject({ enabled: false, support: 'unknown', runtimeVerified: false });
    expect(deploymentEnabled('claude', 'workflow')).toMatchObject({ enabled: false, support: 'unknown' });
  });
});

describe('compileForDeployment', () => {
  it('returns an empty tree for every closed, unsupported, or unknown profile', () => {
    const samples = [
      commandRequest('claude'),
      commandRequest('grok'),
      commandRequest('codex', 'user', {
        nativeEntry: { claudeCommand: false, grokCommand: false, codexPreset: true },
        codexPreset: { slot: 3, label: 'Review', input: 'Review the change' },
      }),
      commandRequest('antigravity'),
      ruleRequest('claude'),
      ruleRequest('codex'),
      ruleRequest('grok'),
      ruleRequest('antigravity'),
      skillRequest('claude'),
      skillRequest('codex'),
      skillRequest('grok'),
      skillRequest('antigravity'),
      ...products.map((product) => ({
        product,
        assetKind: 'prompt',
        scope: 'user',
        slug: 'ah-review',
        content: { kind: 'prompt', description: null, body: 'Copy me', variables: [] },
      })),
    ];
    for (const request of samples) {
      const first = compileForDeployment(request);
      expect(compileForDeployment(request)).toEqual(first);
      expect(first.purpose).toBe('deployment');
      expect(first.deployable).toBe(false);
      expect(first.gateEnabled).toBe(false);
      expect(first.files).toEqual([]);
      expect(first.diagnostics.length).toBeGreaterThan(0);
    }
  });

  it('does not emit fixture bytes or substitute files', () => {
    const command = commandRequest('claude');
    const deployedCommand = compileForDeployment(command);
    const shapedCommand = compileFixture(command);
    expect(deployedCommand.files).toEqual([]);
    expect(shapedCommand.files.length).toBe(1);
    expect(deployedCommand.diagnostics.some((item) => item.message.includes('C-08'))).toBe(true);

    const skill = skillRequest('claude');
    const deployedSkill = compileForDeployment(skill);
    expect(deployedSkill.files).toEqual([]);
    expect(deployedSkill.diagnostics.some((item) => item.message.includes('D-16'))).toBe(true);
    expect(compileFixture(skill).files.length).toBe(3);

    const codexRule = compileForDeployment(ruleRequest('codex'));
    expect(codexRule.files).toEqual([]);
    expect(codexRule.diagnostics.some((item) => item.message.includes('AGENTS.md'))).toBe(true);
    const grokRule = compileForDeployment(ruleRequest('grok'));
    expect(grokRule.files).toEqual([]);
    expect(grokRule.diagnostics.some((item) => item.message.includes('CLAUDE.md'))).toBe(true);
    const agyCommand = compileForDeployment(commandRequest('antigravity'));
    expect(agyCommand.files).toEqual([]);
    expect(agyCommand.diagnostics.some((item) => item.support === 'unknown' && item.message.includes('SKILL.md'))).toBe(true);
    const agyRule = compileForDeployment(ruleRequest('antigravity'));
    expect(agyRule.files).toEqual([]);
    expect(agyRule.diagnostics.some((item) => item.message.includes('GEMINI.md'))).toBe(true);
  });
});

describe('compileFixture commands', () => {
  it('locks Claude and Grok userOnly command bytes', () => {
    for (const product of ['claude', 'grok'] as const) {
      for (const scope of ['user', 'project'] as const) {
        const result = twice(commandRequest(product, scope));
        expect(result.purpose).toBe('fixture-shape');
        expect(result.deployable).toBe(false);
        expect(result.gateEnabled).toBe(false);
        const file = onlyFile(result);
        assertGolden(file, 'user-only-command.md');
        const parsed = parseFrontmatterDocument(file.text);
        expect(parsed.ok).toBe(true);
        if (parsed.ok) {
          expect(parsed.value.values['disable-model-invocation']).toBe(true);
          expect(parsed.value.values['user-invocable']).toBe(true);
        }
        expect(file.text).toContain('\ndisable-model-invocation: true\n');
        expect(file.text).not.toContain('disable-model-invocation: "true"');
        expect(file.packagePath.endsWith('SKILL.md')).toBe(false);
      }
    }
    const claudeProject = onlyFile(twice(commandRequest('claude', 'project')));
    const claudeUser = onlyFile(twice(commandRequest('claude', 'user')));
    expect(claudeProject.logicalRoot).toBe('claudeProjectCommands');
    expect(claudeUser.logicalRoot).toBe('claudeUserCommands');
    expect(claudeProject.packagePath).toBe('.claude/commands/ah-review.md');
    expect(claudeUser.packagePath).toBe('commands/ah-review.md');
    expect(claudeProject.relativePath).toBe('ah-review.md');

    const grokProject = onlyFile(twice(commandRequest('grok', 'project')));
    expect(grokProject.logicalRoot).toBe('grokProjectCommands');
    expect(grokProject.relativePath).toBe('ah-review.md');
    expect(grokProject.relativePath.includes('/')).toBe(false);
    expect(grokProject.packagePath).toBe('.grok/commands/ah-review.md');
  });

  it('uses a Claude subdirectory for one colon namespace and refuses it for Grok', () => {
    const claude = onlyFile(twice(commandRequest('claude', 'project', { callName: 'frontend:component' })));
    expect(claude.relativePath).toBe('frontend/component.md');
    expect(claude.packagePath).toBe('.claude/commands/frontend/component.md');
    assertGolden(claude, 'user-only-command.md');

    const grok = twice(commandRequest('grok', 'project', { callName: 'frontend:component' }));
    expect(grok.files).toEqual([]);
    expect(grok.diagnostics[0]?.message).toContain('colon namespace');
  });

  it('locks escaped, utf-8, and omitted command fields', () => {
    const escaped = onlyFile(
      twice(commandRequest('claude', 'project', { description: 'Say "hi" \\ now' })),
    );
    assertGolden(escaped, 'command-escaped.md');
    const parsed = parseFrontmatterDocument(escaped.text);
    expect(parsed.ok).toBe(true);
    if (parsed.ok) expect(parsed.value.values.description).toBe('Say "hi" \\ now');

    const utf8 = onlyFile(twice(commandRequest('grok', 'user', { description: '检查改动' })));
    assertGolden(utf8, 'command-utf8.md');
    expect(utf8.logicalRoot).toBe('grokUserCommands');

    const omitted = onlyFile(
      twice(commandRequest('claude', 'project', { description: null, argumentHint: null })),
    );
    assertGolden(omitted, 'command-no-description.md');
  });

  it('emits no file when invocation is not userOnly or the disable field is not true', () => {
    for (const invocation of ['modelSelectable', 'always', 'useronly', '']) {
      const result = twice(commandRequest('claude', 'project', { invocation }));
      expect(result.files).toEqual([]);
      expect(result.diagnostics[0]?.code).toBe('VALIDATION');
    }
    for (const disableModelInvocation of [false, 'true', 1, null, 'yes']) {
      const result = twice(commandRequest('grok', 'project', { disableModelInvocation }));
      expect(result.files).toEqual([]);
    }
    const controlHint = twice(commandRequest('claude', 'project', { argumentHint: 'bad\u0001hint' }));
    expect(controlHint.files).toEqual([]);
    expect(controlHint.diagnostics[0]?.message).toContain('control character');

    const antigravity = twice(commandRequest('antigravity'));
    expect(antigravity.files).toEqual([]);
    expect(antigravity.diagnostics[0]?.support).toBe('unknown');
    expect(antigravity.diagnostics[0]?.message).toContain('SKILL.md');
  });
});

describe('compileFixture codex', () => {
  it('refuses an arbitrary /name command', () => {
    const result = twice(commandRequest('codex', 'project', { callName: 'ah-review' }));
    expect(result.files).toEqual([]);
    expect(result.diagnostics[0]?.code).toBe('UNSUPPORTED');
    expect(result.diagnostics[0]?.support).toBe('unsupported');
    expect(result.diagnostics[0]?.message).toContain('/name');
    expect(result.diagnostics[0]?.message).toContain('SKILL.md');
  });

  it('locks preset fragments for explicit slots and an empty label', () => {
    const labeled = onlyFile(
      twice(
        commandRequest('codex', 'user', {
          nativeEntry: { claudeCommand: false, grokCommand: false, codexPreset: true },
          codexPreset: { slot: 3, label: 'Review', input: 'Review the change' },
          body: 'BODY that must not replace input',
        }),
      ),
    );
    assertGolden(labeled, 'codex-preset-label.json');
    expect(labeled.logicalRoot).toBe('codexUserPresetSlot');
    expect(labeled.relativePath).toBe('3');
    expect(labeled.packagePath).toBe('codexUserPresetSlot/3');
    expect(labeled.packagePath).not.toContain('config.toml');
    expect(labeled.text).not.toContain('\n[tui');
    const parsed = JSON.parse(labeled.text) as { replacesConfigToml: boolean; keys: Record<string, string> };
    expect(parsed.replacesConfigToml).toBe(false);
    expect(Object.keys(parsed.keys)).toEqual(['tui.presets.3.input', 'tui.presets.3.label']);
    expect(parsed.keys['tui.presets.3.input']).toBe('Review the change');
    expect(labeled.text).not.toContain('BODY');

    const emptyLabel = onlyFile(
      twice(
        commandRequest('codex', 'project', {
          nativeEntry: { claudeCommand: false, grokCommand: false, codexPreset: true },
          codexPreset: { slot: 0, input: 'Ping' },
        }),
      ),
    );
    assertGolden(emptyLabel, 'codex-preset-empty-label.json');
    expect(emptyLabel.logicalRoot).toBe('codexProjectPresetSlot');
    expect(JSON.parse(emptyLabel.text).keys['tui.presets.0.label']).toBe('');

    const escaped = onlyFile(
      twice(
        commandRequest('codex', 'user', {
          nativeEntry: { claudeCommand: false, grokCommand: false, codexPreset: true },
          codexPreset: { slot: 4, label: '检查', input: 'Say "hi"\nnext' },
        }),
      ),
    );
    assertGolden(escaped, 'codex-preset-escaped.json');
  });

  it('accepts slot bounds and 8000 UTF-8 bytes, and refuses the rest with no files', () => {
    const edge = onlyFile(
      twice(
        commandRequest('codex', 'user', {
          nativeEntry: { claudeCommand: false, grokCommand: false, codexPreset: true },
          codexPreset: { slot: 9, label: '', input: 'a'.repeat(8000) },
        }),
      ),
    );
    expect(JSON.parse(edge.text).keys['tui.presets.9.input']).toBe('a'.repeat(8000));

    const rejected = [
      { slot: 10, label: 'Review', input: 'Review the change' },
      { slot: -1, label: 'Review', input: 'Review the change' },
      { slot: 1.5, label: 'Review', input: 'Review the change' },
      { slot: '3', label: 'Review', input: 'Review the change' },
      { slot: 1, label: 'Review', input: `!${'a'.repeat(10)}` },
      { slot: 1, label: 'Review', input: 'a'.repeat(8001) },
      { slot: 1, label: 'Review', input: `${'😀'.repeat(2000)}a` },
      { slot: 1, label: 1, input: 'Ping' },
      { slot: 1, input: '' },
    ];
    for (const codexPreset of rejected) {
      const result = twice(
        commandRequest('codex', 'user', {
          nativeEntry: { claudeCommand: false, grokCommand: false, codexPreset: true },
          parameters: [],
          codexPreset,
        }),
      );
      expect(result.files).toEqual([]);
      expect(result.diagnostics.length).toBeGreaterThan(0);
    }

    const presetAndParameters = twice(
      commandRequest('codex', 'user', {
        nativeEntry: { claudeCommand: false, grokCommand: false, codexPreset: true },
        parameters: [{ name: 'path', description: null, required: false, valueType: 'string' }],
        codexPreset: { slot: 2, label: null, input: 'Ping' },
      }),
    );
    expect(presetAndParameters.files).toEqual([]);
  });
});

describe('compileFixture prompts and rules', () => {
  it('creates no agent file for a prompt', () => {
    for (const product of products) {
      const result = twice({
        product,
        assetKind: 'prompt',
        scope: 'user',
        slug: 'ah-review',
        content: { kind: 'prompt', description: 'Review prompt', body: 'Review {{topic}}', variables: [] },
      });
      expect(result.files).toEqual([]);
      expect(result.diagnostics[0]?.code).toBe('UNSUPPORTED');
      expect(result.diagnostics[0]?.message).toContain('no agent files');
    }
  });

  it('locks Claude paths rules and refuses other rule outputs', () => {
    const claude = onlyFile(twice(ruleRequest('claude')));
    assertGolden(claude, 'claude-rule.md');
    expect(claude.logicalRoot).toBe('claudeProjectRules');
    expect(claude.relativePath).toBe('agent-hub/ah-review.md');
    expect(claude.packagePath).toBe('.claude/rules/agent-hub/ah-review.md');
    const parsed = parseFrontmatterDocument(claude.text);
    expect(parsed.ok).toBe(true);
    if (parsed.ok) expect(Object.keys(parsed.value.values)).toEqual(['paths']);
    expect(claude.text).not.toContain('always');
    expect(claude.text).not.toContain('manual');
    expect(claude.text).not.toContain('model');

    const projectRule = ruleRequest('claude');
    const projectContent = projectRule.content as Record<string, unknown>;
    const userRule = onlyFile(twice({ ...projectRule, scope: 'user', content: { ...projectContent, scope: 'user' } }));
    expect(userRule.logicalRoot).toBe('claudeUserRules');
    expect(userRule.text).toBe(claude.text);

    for (const [product, token] of [
      ['codex', 'AGENTS.md'],
      ['grok', '.grok/rules'],
      ['antigravity', 'GEMINI.md'],
    ] as const) {
      const result = twice(ruleRequest(product));
      expect(result.files).toEqual([]);
      expect(result.diagnostics[0]?.message).toContain(token);
    }

    for (const extra of [{ always: true }, { manual: true }, { model: 'auto' }, { activation: 'always_on' }, { pathPatterns: [] }, { pathPatterns: [''] }]) {
      const result = twice(ruleRequest('claude', extra));
      expect(result.files).toEqual([]);
    }
    const literalDirectory = onlyFile(twice(ruleRequest('claude', { pathPatterns: ['src/payments'] })));
    expect(literalDirectory.text).toContain('"src/payments"');
  });
});

describe('compileFixture skills', () => {
  it('locks the shared package file list and still refuses deployment', () => {
    for (const product of products) {
      const result = twice(skillRequest(product));
      expect(result.deployable).toBe(false);
      expect(result.gateEnabled).toBe(false);
      expect(result.files.map((file) => file.packagePath)).toEqual([
        '.agents/skills/ah-review/SKILL.md',
        '.agents/skills/ah-review/refs/note.txt',
        '.agents/skills/ah-review/scripts/run.sh',
      ]);
      expect(result.files.map((file) => file.relativePath)).toEqual([
        'ah-review/SKILL.md',
        'ah-review/refs/note.txt',
        'ah-review/scripts/run.sh',
      ]);
      expect(result.files.every((file) => file.logicalRoot === 'agentsProjectSkills' && file.nodeKind === 'file')).toBe(true);
      expect(result.files.some((file) => file.packagePath.includes('.claude') || file.packagePath.endsWith('skills.json'))).toBe(false);
      const skill = result.files[0];
      const note = result.files[1];
      const script = result.files[2];
      if (skill === undefined || note === undefined || script === undefined) throw new Error('missing skill file');
      assertGolden(skill, 'skill/SKILL.md');
      assertGolden(note, 'skill/refs/note.txt');
      assertGolden(script, 'skill/scripts/run.sh');
      expect(script.executable).toBe(true);
      expect(note.executable).toBe(false);
    }
    const reversed = twice(skillRequest('codex', skillFiles().reverse()));
    expect(reversed.files.map((file) => file.relativePath)).toEqual([
      'ah-review/SKILL.md',
      'ah-review/refs/note.txt',
      'ah-review/scripts/run.sh',
    ]);
    expect(compileForDeployment(skillRequest('grok')).files).toEqual([]);
  });

  it('refuses broken YAML and a digest mismatch with no files', () => {
    const files = skillFiles();
    const broken = files.map((file) =>
      file.relativePath === 'SKILL.md'
        ? {
            ...file,
            text: '---\ndescription: [unterminated\ndisable-model-invocation: true\n---\n\nmarker\n',
            byteLength: utf8ByteLength('---\ndescription: [unterminated\ndisable-model-invocation: true\n---\n\nmarker\n'),
            digest: createHash('sha256')
              .update('---\ndescription: [unterminated\ndisable-model-invocation: true\n---\n\nmarker\n', 'utf8')
              .digest('hex'),
          }
        : file,
    );
    const badYaml = twice(skillRequest('claude', broken));
    expect(badYaml.files).toEqual([]);
    expect(badYaml.diagnostics[0]?.message).toContain('C-08');

    const mismatched = files.map((file) => (file.relativePath === 'refs/note.txt' ? { ...file, digest: '0'.repeat(64) } : file));
    expect(twice(skillRequest('claude', mismatched)).files).toEqual([]);
  });

  it('parses a folded skill description and does not rewrite the file', () => {
    const text = [
      '---',
      'name: inwit',
      'description: >',
      '  Operate the Inwit learning app over HTTP: capture notes, create documents,',
      '  chat-to-cards, review queues, search, topics, maps, and jobs.',
      '---',
      '',
      '# Inwit',
      '',
    ].join('\n');
    const parsed = parseFrontmatterDocument(text);
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    expect(parsed.value.values.name).toBe('inwit');
    expect(parsed.value.values.description).toBe(
      'Operate the Inwit learning app over HTTP: capture notes, create documents, chat-to-cards, review queues, search, topics, maps, and jobs.\n',
    );
    expect(parsed.value.values.description).toContain('Operate the Inwit learning app over HTTP');
    expect(parsed.value.body).toBe('\n# Inwit\n');

    const request = {
      ...skillRequest('claude', [
        {
          relativePath: 'SKILL.md',
          mediaType: 'text/markdown',
          executable: false,
          text,
          byteLength: utf8ByteLength(text),
          digest: createHash('sha256').update(text, 'utf8').digest('hex'),
        },
      ]),
      slug: 'inwit',
    };
    const shaped = twice(request);
    expect(shaped.files.map((file) => file.text)).toEqual([text]);
    expect(shaped.deployable).toBe(false);
    expect(compileForDeployment(request).files).toEqual([]);
  });
});

describe('parseFrontmatterDocument block scalars', () => {
  it('folds, preserves literal newlines, and strips the final newline for >- and |-', () => {
    const folded = parseFrontmatterDocument(
      ['---', 'description: >', '  first line', '  second line', '', '  third line', '---', ''].join('\n'),
    );
    expect(folded.ok).toBe(true);
    if (folded.ok) expect(folded.value.values.description).toBe('first line second line\nthird line\n');

    const strippedFold = parseFrontmatterDocument(
      ['---', 'description: >-', '  first line', '  second line', '', '  third line', '---', ''].join('\n'),
    );
    expect(strippedFold.ok).toBe(true);
    if (strippedFold.ok) expect(strippedFold.value.values.description).toBe('first line second line\nthird line');

    const literal = parseFrontmatterDocument(
      ['---', 'description: |', '  first', '    nested', '', '  third', '---', ''].join('\n'),
    );
    expect(literal.ok).toBe(true);
    if (literal.ok) expect(literal.value.values.description).toBe('first\n  nested\n\nthird\n');

    const strippedLiteral = parseFrontmatterDocument(
      ['---', 'description: |-', '  first', '  second', '', '  third', '---', ''].join('\n'),
    );
    expect(strippedLiteral.ok).toBe(true);
    if (strippedLiteral.ok) expect(strippedLiteral.value.values.description).toBe('first\nsecond\n\nthird');

    const kept = parseFrontmatterDocument(
      [
        '---',
        'description: |',
        '  keep: colon "quotes" and | pipes',
        'name: inwit',
        'disable-model-invocation: false',
        '---',
        '',
      ].join('\n'),
    );
    expect(kept.ok).toBe(true);
    if (kept.ok) {
      expect(kept.value.values.description).toBe('keep: colon "quotes" and | pipes\n');
      expect(kept.value.values.name).toBe('inwit');
      expect(kept.value.values['disable-model-invocation']).toBe(false);
    }
  });

  it('requires continuation lines to be indented deeper than the key', () => {
    const stopped = parseFrontmatterDocument(
      ['---', 'description: >', '  hello', '  world', 'name: inwit', '---', ''].join('\n'),
    );
    expect(stopped.ok).toBe(true);
    if (stopped.ok) {
      expect(stopped.value.values.description).toBe('hello world\n');
      expect(stopped.value.values.name).toBe('inwit');
    }

    const flat = parseFrontmatterDocument(['---', 'description: >', 'hello', '---', ''].join('\n'));
    expect(flat.ok).toBe(false);

    const sameIndent = parseFrontmatterDocument(['---', 'description: |', 'hello', '---', ''].join('\n'));
    expect(sameIndent.ok).toBe(false);
  });

  it('still rejects unterminated quotes, tabs, and illegal scalars', () => {
    const rejected = [
      '---\ndescription: "unterminated\n---\n',
      "---\ndescription: 'unterminated\n---\n",
      '---\nname:\tbad\n---\n',
      '---\ndescription: >\n\thello\n---\n',
      '---\ndescription: yes\n---\n',
      '---\ndescription: [unterminated\n---\n',
      '---\ndescription: >+\n  hello\n---\n',
      '---\ndescription: |2\n  hello\n---\n',
      '---\ndescription: > hello\n---\n',
      '---\ndescription: | hello\n---\n',
    ];
    for (const text of rejected) {
      const parsed = parseFrontmatterDocument(text);
      expect(parsed.ok).toBe(false);
    }
  });
});
