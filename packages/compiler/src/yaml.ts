export type YamlValue = string | boolean | readonly string[] | Readonly<Record<string, string>>;

export interface ParsedFrontmatter {
  readonly values: Readonly<Record<string, YamlValue>>;
  readonly body: string;
}

export type YamlResult<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly error: string };

const KEY_LINE = /^([A-Za-z][A-Za-z0-9_-]*):(?: (.*))?$/;
// Keep in sync with Core's parseScalar: Unicode text, no controls or line separators.
// A plain scalar may start with punctuation such as 「【」. YAML indicators are
// rejected before this pattern, including a leading comment or block marker.
const PLAIN = /^[\p{L}\p{M}\p{N}\p{P}\p{S} ]+$/u;

/** Double-quoted YAML scalar. Rejects control characters we will not emit. */
export function quoteYamlString(value: string): YamlResult<string> {
  let out = '"';
  for (const char of value) {
    const code = char.codePointAt(0) ?? 0;
    if (code === 0x5c) out += '\\\\';
    else if (code === 0x22) out += '\\"';
    else if (code === 0x0a) out += '\\n';
    else if (code === 0x0d) out += '\\r';
    else if (code === 0x09) out += '\\t';
    else if (code < 0x20) return { ok: false, error: 'YAML string contains an unsupported control character' };
    else out += char;
  }
  return { ok: true, value: `${out}"` };
}

export function parseFrontmatterDocument(text: string): YamlResult<ParsedFrontmatter> {
  if (text.includes('\r') || text.includes('\0')) return { ok: false, error: 'YAML frontmatter contains CR or NUL' };
  if (!text.startsWith('---\n')) return { ok: false, error: 'YAML frontmatter must open with ---' };
  const rest = text.slice(4);
  const end = rest.indexOf('\n---\n');
  if (end < 0) return { ok: false, error: 'YAML frontmatter is not closed' };
  const head = rest.slice(0, end);
  const body = rest.slice(end + '\n---\n'.length);
  const parsed = parseFrontmatterBody(head);
  if (!parsed.ok) return parsed;
  return { ok: true, value: { values: parsed.value, body } };
}

type BlockHeader = { readonly style: 'folded' | 'literal'; readonly chomp: 'clip' | 'strip' };

function parseFrontmatterBody(head: string): YamlResult<Readonly<Record<string, YamlValue>>> {
  const values: Record<string, YamlValue> = {};
  let listKey: string | null = null;
  const lines = head.length === 0 ? [] : head.split('\n');
  for (let index = 0; index < lines.length; index += 1) {
    const line = lines[index];
    if (line === undefined) return { ok: false, error: 'YAML frontmatter line is missing' };
    if (line.includes('\t')) return { ok: false, error: 'YAML frontmatter contains a tab' };
    if (line.startsWith('  - ')) {
      if (listKey === null) return { ok: false, error: 'YAML list item has no key' };
      const scalar = parseScalar(line.slice(4));
      if (!scalar.ok) return scalar;
      if (typeof scalar.value !== 'string') return { ok: false, error: 'YAML list items must be strings' };
      const current = values[listKey];
      if (!Array.isArray(current)) return { ok: false, error: 'YAML list item follows a scalar' };
      values[listKey] = [...current, scalar.value];
      continue;
    }
    if (line.startsWith(' ') || line.startsWith('-') || line.length === 0) {
      return { ok: false, error: 'YAML frontmatter line is not a key' };
    }
    const matched = KEY_LINE.exec(line);
    if (!matched) return { ok: false, error: 'YAML key is not accepted' };
    const key = matched[1];
    if (key === undefined || Object.prototype.hasOwnProperty.call(values, key)) {
      return { ok: false, error: 'YAML frontmatter repeats a key' };
    }
    listKey = null;
    const raw = matched[2];
    if (key === 'metadata' && raw === undefined) {
      const metadata: Record<string, string> = Object.create(null) as Record<string, string>;
      while (index + 1 < lines.length && lines[index + 1]?.startsWith(' ')) {
        const entry = lines[++index] ?? '';
        const match = /^  ([A-Za-z][A-Za-z0-9_-]*): (.+)$/.exec(entry);
        const name = match?.[1];
        const value = match?.[2];
        if (name === undefined || value === undefined || Object.prototype.hasOwnProperty.call(metadata, name)) {
          return { ok: false, error: 'YAML metadata requires unique string keys with two-space indentation' };
        }
        const scalar = parseScalar(value);
        if (!scalar.ok) return scalar;
        if (typeof scalar.value !== 'string') return { ok: false, error: 'YAML metadata values must be strings' };
        metadata[name] = scalar.value;
      }
      values[key] = metadata;
      continue;
    }
    if (raw === undefined) {
      values[key] = [];
      listKey = key;
      continue;
    }
    const header = parseBlockHeader(raw);
    if (header !== null) {
      const block = readBlockScalar(lines, index + 1, header);
      if (!block.ok) return block;
      values[key] = block.value;
      index = block.nextIndex - 1;
      continue;
    }
    const scalar = parseScalar(raw);
    if (!scalar.ok) return scalar;
    if (typeof scalar.value !== 'string' && typeof scalar.value !== 'boolean') {
      return { ok: false, error: 'YAML scalar is not a string or boolean' };
    }
    values[key] = scalar.value;
  }
  return { ok: true, value: values };
}

function parseBlockHeader(raw: string): BlockHeader | null {
  if (raw === '>') return { style: 'folded', chomp: 'clip' };
  if (raw === '>-') return { style: 'folded', chomp: 'strip' };
  if (raw === '|') return { style: 'literal', chomp: 'clip' };
  if (raw === '|-') return { style: 'literal', chomp: 'strip' };
  return null;
}

function readBlockScalar(
  lines: readonly string[],
  start: number,
  header: BlockHeader,
): { ok: true; readonly value: string; readonly nextIndex: number } | { ok: false; readonly error: string } {
  const content: string[] = [];
  let index = start;
  for (; index < lines.length; index += 1) {
    const line = lines[index];
    if (line === undefined) return { ok: false, error: 'YAML frontmatter line is missing' };
    if (line.includes('\t')) return { ok: false, error: 'YAML frontmatter contains a tab' };
    const spaces = leadingSpaces(line);
    if (spaces === line.length) {
      content.push('');
      continue;
    }
    // Keys stay at column 0. A continuation has to be indented deeper than its key.
    if (spaces < 1) break;
    content.push(line);
  }
  const stripped = stripBlockIndent(content);
  if (!stripped.ok) return stripped;
  const rendered = header.style === 'folded' ? foldBlock(stripped.value) : literalBlock(stripped.value);
  return { ok: true, value: applyChomp(rendered, header.chomp), nextIndex: index };
}

function stripBlockIndent(lines: readonly string[]): YamlResult<readonly string[]> {
  let indent = Number.POSITIVE_INFINITY;
  for (const line of lines) {
    if (line.length === 0) continue;
    const spaces = leadingSpaces(line);
    if (spaces < indent) indent = spaces;
  }
  if (!Number.isFinite(indent)) return { ok: true, value: lines };
  if (indent < 1) return { ok: false, error: 'YAML block scalar is not indented' };
  return { ok: true, value: lines.map((line) => (line.length === 0 ? '' : line.slice(indent))) };
}

function leadingSpaces(line: string): number {
  let count = 0;
  while (line.charCodeAt(count) === 0x20) count += 1;
  return count;
}

// `>` joins adjacent non-empty lines with one space. A blank line becomes a newline.
// Clip keeps one trailing newline. `-` strips trailing newlines.
function foldBlock(lines: readonly string[]): string {
  let text = '';
  let join = false;
  for (const line of lines) {
    if (line.length === 0) {
      text += '\n';
      join = false;
      continue;
    }
    if (join) text += ' ';
    text += line;
    join = true;
  }
  if (text.length === 0) return '';
  return text.endsWith('\n') ? text : `${text}\n`;
}

function literalBlock(lines: readonly string[]): string {
  if (lines.length === 0) return '';
  return `${lines.join('\n')}\n`;
}

function applyChomp(text: string, chomp: 'clip' | 'strip'): string {
  let end = text.length;
  while (end > 0 && text.charCodeAt(end - 1) === 0x0a) end -= 1;
  const trimmed = text.slice(0, end);
  if (chomp === 'strip' || text.length === 0) return trimmed;
  return `${trimmed}\n`;
}

function parseScalar(raw: string): YamlResult<string | boolean> {
  if (raw === 'true') return { ok: true, value: true };
  if (raw === 'false') return { ok: true, value: false };
  if (raw === 'null' || raw === '~' || raw === 'yes' || raw === 'no' || raw === 'on' || raw === 'off') {
    return { ok: false, error: 'YAML scalar is not a legal boolean or string' };
  }
  if (raw.startsWith('"')) return parseDouble(raw);
  if (raw.startsWith("'")) return parseSingle(raw);
  if (/^[[\]{}&*!|>%@]/.test(raw)) return { ok: false, error: 'YAML flow or tagged scalar is rejected' };
  if (/^[-?:,#]/.test(raw)) return { ok: false, error: 'YAML plain scalar is rejected' };
  if (/:(?:[ \t]|$)|[ \t]#/.test(raw)) return { ok: false, error: 'YAML plain scalar contains a mapping or comment indicator' };
  if (!PLAIN.test(raw)) return { ok: false, error: 'YAML plain scalar is rejected' };
  return { ok: true, value: raw };
}

function parseDouble(raw: string): YamlResult<string> {
  if (raw.length < 2 || !raw.endsWith('"')) return { ok: false, error: 'YAML double-quoted string is not closed' };
  let out = '';
  for (let index = 1; index < raw.length - 1; index += 1) {
    const char = raw[index];
    if (char === undefined) return { ok: false, error: 'YAML double-quoted string is truncated' };
    if (char === '\\') {
      if (index + 1 >= raw.length - 1) return { ok: false, error: 'YAML double-quoted escape is rejected' };
      const next = raw[index + 1];
      if (next === '\\') out += '\\';
      else if (next === '"') out += '"';
      else if (next === 'n') out += '\n';
      else if (next === 't') out += '\t';
      else if (next === 'r') out += '\r';
      else return { ok: false, error: 'YAML double-quoted escape is rejected' };
      index += 1;
      continue;
    }
    if (char === '"') return { ok: false, error: 'YAML double-quoted string has a bare quote' };
    if (char.charCodeAt(0) < 0x20) return { ok: false, error: 'YAML double-quoted string has a control character' };
    out += char;
  }
  return { ok: true, value: out };
}

function parseSingle(raw: string): YamlResult<string> {
  if (raw.length < 2 || !raw.endsWith("'")) return { ok: false, error: 'YAML single-quoted string is not closed' };
  let out = '';
  for (let index = 1; index < raw.length - 1; index += 1) {
    const char = raw[index];
    if (char === undefined) return { ok: false, error: 'YAML single-quoted string is truncated' };
    if (char === "'") {
      if (index + 1 >= raw.length - 1 || raw[index + 1] !== "'") return { ok: false, error: 'YAML single-quoted string is not closed' };
      out += "'";
      index += 1;
      continue;
    }
    out += char;
  }
  return { ok: true, value: out };
}

/**
 * Skill intake extracts only installation semantics. Extensions remain opaque in
 * the original SKILL.md, matching Core SkillFrontmatterParser; this is not a
 * general YAML decoder. Command/rule callers retain parseFrontmatterDocument.
 */
export function parseSkillFrontmatterDocument(text: string): YamlResult<ParsedFrontmatter> {
  if (text.includes('\r') || text.includes('\0')) return { ok: false, error: 'YAML frontmatter contains CR or NUL' };
  if (!text.startsWith('---\n')) return { ok: false, error: 'YAML frontmatter must open with ---' };
  const end = text.indexOf('\n---\n', 4);
  if (end < 0) return { ok: false, error: 'YAML frontmatter is not closed' };
  const lines = text.slice(4, end).split('\n');
  const seen = new Set<string>();
  const core: string[] = [];
  for (let index = 0; index < lines.length; index += 1) {
    const line = lines[index] ?? '';
    if (line.includes('\t')) return { ok: false, error: 'YAML frontmatter contains a tab' };
    if (!line.trim() || line.trim().startsWith('#')) continue;
    const match = KEY_LINE.exec(line);
    const key = match?.[1];
    if (key === undefined) return { ok: false, error: 'YAML key is not accepted' };
    if (seen.has(key)) return { ok: false, error: 'YAML frontmatter repeats a key' };
    seen.add(key);
    const raw = match?.[2];
    if (!['name', 'description', 'disable-model-invocation'].includes(key)) {
      while (index + 1 < lines.length) {
        const nested = lines[index + 1] ?? '';
        if (nested.includes('\t')) return { ok: false, error: 'YAML frontmatter contains a tab' };
        if (!nested.trim() || nested.trim().startsWith('#') || nested.startsWith(' ') || nested.startsWith('- ')) index += 1;
        else break;
      }
      continue;
    }
    if (raw === undefined) return { ok: false, error: 'Installation fields must be scalars' };
    const header = parseBlockHeader(raw.trim());
    if (key === 'description' && header === null && !raw.startsWith('"') && !raw.startsWith("'")) {
      const first = parseScalar(raw);
      if (first.ok && typeof first.value === 'string') {
        const parts = [first.value];
        while (index + 1 < lines.length && lines[index + 1]?.startsWith(' ')) {
          const continuation = (lines[index + 1] ?? '').trim();
          if (continuation.includes('\t')) return { ok: false, error: 'YAML frontmatter contains a tab' };
          const scalar = parseScalar(continuation);
          if (!scalar.ok || typeof scalar.value !== 'string') break;
          parts.push(scalar.value);
          index += 1;
        }
        core.push(`${key}: ${parts.join(' ')}`);
        continue;
      }
    }
    core.push(header === null ? line : `${key}: ${raw.trim()}`);
    if (header !== null) {
      let indent: number | undefined;
      while (index + 1 < lines.length) {
        const nested = lines[index + 1] ?? '';
        if (nested.includes('\t')) return { ok: false, error: 'YAML frontmatter contains a tab' };
        if (nested.length && !nested.startsWith(' ')) break;
        if (nested.trim()) {
          const spaces = leadingSpaces(nested);
          indent ??= spaces;
          if (spaces < indent) return { ok: false, error: 'YAML block scalar is not indented deeply enough' };
        }
        core.push(nested);
        index += 1;
      }
    }
  }
  const parsed = parseFrontmatterBody(core.join('\n'));
  if (!parsed.ok) return parsed;
  const values = parsed.value;
  for (const key of ['name', 'description']) {
    if (values[key] !== undefined && typeof values[key] !== 'string') return { ok: false, error: 'YAML scalar is not a string' };
  }
  if (typeof values.description === 'string' && !values.description.trim()) return { ok: false, error: 'description is empty' };
  if (values['disable-model-invocation'] !== undefined && typeof values['disable-model-invocation'] !== 'boolean') {
    return { ok: false, error: 'SKILL.md disable-model-invocation must be a YAML boolean when present' };
  }
  return { ok: true, value: { values, body: text.slice(end + 5) } };
}
