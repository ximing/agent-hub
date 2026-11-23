export function isUniqueViolation(error: unknown): boolean {
  let current: unknown = error;
  for (let depth = 0; depth < 5 && current !== undefined && current !== null; depth += 1) {
    if (typeof current === 'object' && 'code' in current && (current as { code: unknown }).code === '23505') {
      return true;
    }
    if (typeof current !== 'object' || !('cause' in current)) return false;
    current = (current as { cause: unknown }).cause;
  }
  return false;
}
