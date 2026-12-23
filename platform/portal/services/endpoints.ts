import { fields, name } from './source'

export type Endpoint = {
  name: string
  http: boolean
  external?: boolean
  basePath?: string
  schema?: { kind: 'OpenAPI' | 'Other', content?: string }
}

export function endpoints(value: unknown): Endpoint[] | undefined {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return
  const result: Endpoint[] = []
  for (const [key, entry] of Object.entries(value)) {
    const ep = fields(entry)
    if (!name(key) || !Object.keys(ep).length) return
    const schema = fields(ep.schema)
    const content = typeof schema.content === 'string' && schema.content.trim() ? schema.content : undefined
    const kind = typeof schema.type === 'string' && schema.type.toLowerCase() === 'openapi' ? 'OpenAPI' : 'Other'
    result.push({
      name: key, http: ep.type === 'HTTP',
      external: ep.visibility === undefined ? undefined : Array.isArray(ep.visibility) && ep.visibility.includes('external'),
      basePath: ep.basePath === undefined ? '/' : typeof ep.basePath === 'string' ? ep.basePath : '',
      schema: ep.schema == null ? undefined : { kind, content },
    })
  }
  return result.sort((a, b) => a.name.localeCompare(b.name))
}

export function safePath(path: string) {
  return /^\/[a-zA-Z0-9._~/-]*$/.test(path) && !path.includes('//') &&
    !path.split('/').some(part => part === '.' || part === '..')
}

export function definitionChanges(before?: Endpoint[], after?: Endpoint[]): string[] {
  if (!before || !after) return ['API comparison unavailable']
  const changes: string[] = []
  const names = new Set([...before, ...after].map(item => item.name))
  for (const key of names) {
    const left = before.find(item => item.name === key)?.schema
    const right = after.find(item => item.name === key)?.schema
    if (!left && !right) continue
    if (!left) changes.push(`${key} · ${right?.kind} definition added`)
    else if (!right) changes.push(`${key} · ${left.kind} definition removed`)
    else if (!left.content || !right.content) changes.push(`${key} · Definition comparison unavailable`)
    else if (left.kind !== right.kind || left.content !== right.content) changes.push(`${key} · Definition changed`)
  }
  return changes.length ? changes : ['API definitions unchanged']
}
