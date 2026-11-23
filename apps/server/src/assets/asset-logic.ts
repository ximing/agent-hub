const ILIKE_SPECIAL = /[\\%_]/g;

export function ilikeContainsPattern(term: string): string {
  return `%${term.replace(ILIKE_SPECIAL, (char) => `\\${char}`)}%`;
}
