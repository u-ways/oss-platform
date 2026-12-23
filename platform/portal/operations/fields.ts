// Project only the fields we can explain. Source records can include entire pod
// templates, annotation maps, event messages and other private data.
export type Fields = Record<string, unknown>

export function fields(value: unknown): Fields {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
    ? value as Fields
    : {}
}

export function records(value: unknown): Fields[] {
  return Array.isArray(value) ? value.map(fields) : []
}

export function one<T>(items: T[]): T | undefined {
  return items.length === 1 ? items[0] : undefined
}

export function choice<T extends string>(value: unknown, allowed: readonly T[]): T | undefined {
  return allowed.find(item => value === item)
}

export function name(value: unknown): string | undefined {
  if (typeof value !== 'string' || value.length > 253) return undefined
  return value.split('.').every(part => /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/.test(part))
    ? value
    : undefined
}

export function count(value: unknown): number | undefined {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : undefined
}

export function timestamp(value: unknown): string | undefined {
  if (typeof value !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,9})?(Z|[+-]\d\d:\d\d)$/.test(value)) {
    return undefined
  }
  const date = new Date(value)
  return Number.isFinite(date.getTime()) ? date.toISOString() : undefined
}
