export type Fields = Record<string, unknown>
export type Failure = 'denied' | 'empty' | 'unavailable'
export type Reading<T> =
  | { state: 'ready' | 'stale', data: T, observedAt: string }
  | { state: 'loading' | Failure }

export function fields(value: unknown): Fields {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Fields : {}
}

export function array(value: unknown): unknown[] {
  return Array.isArray(value) ? value : []
}

export function identifier(value: unknown): value is string {
  return typeof value === 'string' && value.length <= 63 && /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/.test(value)
}

export function timestamp(value: unknown): string | undefined {
  if (typeof value !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)$/.test(value)) return undefined
  return Number.isFinite(Date.parse(value)) ? value : undefined
}

export class ReadError extends Error {
  constructor(readonly state: Failure = 'unavailable') {
    super(state)
  }
}

export function failure(error: unknown): { state: Failure } {
  return { state: error instanceof ReadError ? error.state : 'unavailable' }
}

// Only these reads are available to the shell. Feature modules receive PortalHost,
// never the discovery service, credentials, fetch API or a caller-supplied URL.
const endpoints = [
  'entities/by-query', 'platform-resource/definition', 'workload', 'release-bindings',
  'component-release', 'resourcetree', 'resource-events', 'evaluate-with-context', 'multiget',
] as const
export type Read = (endpoint: typeof endpoints[number], query: Record<string, string>,
                    signal: AbortSignal) => Promise<unknown>
export type Connection = {
  origin: string
  identity(): Promise<string>
  discover(plugin: 'catalog' | 'openchoreo' | 'permission' | 'user-settings'): Promise<string>
  fetch(url: string, options: RequestInit): Promise<Response>
}

// The native storage wrapper can silently fall back to an unscoped browser
// bucket if sign-in expires. Only write to the authenticated Backstage bucket.
export async function saveStars(connection: Connection, account: string, refs: string[], parent: AbortSignal) {
  const base = await connection.discover('user-settings')
  const url = new URL(`${base}/buckets/default.starredEntities/keys/entityRefs`, connection.origin)
  if (url.origin !== connection.origin || url.username || url.password || url.search || url.hash) throw new ReadError()
  const signal = AbortSignal.any([parent, AbortSignal.timeout(12000)])
  if (!account || await connection.identity() !== account) throw new ReadError('denied')
  signal.throwIfAborted()
  const response = await connection.fetch(url.href, {
    method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ value: refs }),
    cache: 'no-store', redirect: 'error', referrerPolicy: 'no-referrer', signal,
  })
  if (!response.ok) throw new ReadError()
}

export function connect(connection: Connection, account: string, invalidate: () => void): Read {
  async function check(signal: AbortSignal) {
    signal.throwIfAborted()
    const current = await connection.identity().catch(() => '')
    signal.throwIfAborted()
    if (!account || current !== account) {
      invalidate()
      throw new ReadError('denied')
    }
  }

  return async (endpoint, query, parent) => {
    if (!endpoints.includes(endpoint)) throw new ReadError()
    const signal = AbortSignal.any([parent, AbortSignal.timeout(12000)])
    const permission = endpoint === 'evaluate-with-context'
    const plugin = permission ? 'permission' : endpoint === 'multiget' ? 'user-settings'
      : endpoint === 'entities/by-query' ? 'catalog' : 'openchoreo'
    const base = await connection.discover(plugin)
    const url = new URL(`${base}/${endpoint}`, connection.origin)
    if (url.origin !== connection.origin || url.username || url.password || url.search || url.hash) throw new ReadError()
    // The policy module accepts a POST for this read-only evaluation. The target
    // permission and payload are fixed here, independent of the feature module.
    let options: RequestInit = { method: 'GET' }
    if (permission) {
      const { resourceRef, environment } = query
      if (!identifier(environment) || !/^component:[a-z0-9-]+\/[a-z0-9-]+$/.test(resourceRef)) throw new ReadError()
      options = {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ permissionName: 'openchoreo.releasebinding.view', resourceRef, environment }),
      }
    } else if (endpoint === 'multiget') {
      options = {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ items: [{ bucket: 'default.starredEntities', key: 'entityRefs' }] }),
      }
    } else {
      url.search = new URLSearchParams(query).toString()
    }
    await check(signal)
    const response = await connection.fetch(url.href, {
      ...options, cache: 'no-store', redirect: 'error', referrerPolicy: 'no-referrer', signal,
    })
    if (response.status === 401 || response.status === 403) throw new ReadError('denied')
    if (response.status === 404 && endpoint === 'workload') throw new ReadError('empty')
    if (!response.ok || Number(response.headers.get('content-length')) > 8_000_000) throw new ReadError()
    const data: unknown = await response.json()
    // Some transports cannot cancel in flight. Never publish an earlier account's reply.
    await check(signal)
    return data
  }
}
