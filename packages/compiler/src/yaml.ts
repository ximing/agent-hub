export type YamlValue = string | boolean | readonly string[];

export interface ParsedFrontmatter {
  readonly values: Readonly<Record<string, YamlValue>>;
  readonly body: string;
}

export type YamlResult<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly error: string };

const KEY_LINE = /^([A-Za-z][A-Za-z0-9_-]*):(?: (.*))?$/;
const PLAIN = /^[A-Za-z0-9][A-Za-z0-9 ._+/-]*$/;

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

function parseFrontmatterBody(head: string): YamlResult<Readonly<Record<string, YamlValue>>> {
  const values: Record<string, YamlValue> = {};
  let listKey: string | null = null;
  const lines = head.length === 0 ? [] : head.split('\n');
  for (const line of lines) {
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
    if (raw === undefined) {
      values[key] = [];
      listKey = key;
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

function parseScalar(raw: string): YamlResult<string | boolean> {
  if (raw === 'true') return { ok: true, value: true };
  if (raw === 'false') return { ok: true, value: false };
  if (raw === 'null' || raw === '~' || raw === 'yes' || raw === 'no' || raw === 'on' || raw === 'off') {
    return { ok: false, error: 'YAML scalar is not a legal boolean or string' };
  }
  if (raw.startsWith('"')) return parseDouble(raw);
  if (raw.startsWith("'")) return parseSingle(raw);
  if (/[[\]{},&*!|>%@`#:]/.test(raw)) return { ok: false, error: 'YAML flow or tagged scalar is rejected' };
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
      if (raw[index + 1] !== "'") return { ok: false, error: 'YAML single-quoted string is not closed' };
      out += "'";
      index += 1;
      continue;
    }
    out += char;
  }
  return { ok: true, value: out };
}
