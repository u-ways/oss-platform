import { array, failure, fields, identifier, ReadError, timestamp, type Fields, type Read } from './access'
import { environments, type Directory, type Entry } from './catalogue'
import type { PortalContext } from './contract'
import { appsGateway } from './gateway'

export type ServiceId = Omit<PortalContext, 'environment'>
export type Binding = {
  name: string
  releaseName: string
  environment: string
  updated?: string
  lastSpecUpdateTime?: string
  state: 'Ready' | 'Not ready' | 'Failed' | 'Suspended' | 'Pending' | 'Unknown'
  conditions: Fields[]
  routes: Fields[]
  configurationChanges: Record<string, { releaseName: string, settings: string[] }>
}

export function selector(id: ServiceId) {
  return { namespaceName: id.namespace, projectName: id.project, componentName: id.component }
}

export type ReleaseAccess = ReadonlyMap<string, 'allowed' | 'denied' | 'unavailable'>

// A readable Environment and even a successful list of bindings do not prove
// releasebinding:view for that component in that environment.
export async function releaseAccess(read: Read, directory: Directory, service: Entry,
                                    signal: AbortSignal): Promise<ReleaseAccess> {
  const names = environments(directory, service)
  if (names.length > 20) throw new ReadError()
  return new Map(await Promise.all(names.map(async environment => {
    try {
      const { allowed } = fields(await read('evaluate-with-context', { resourceRef: service.ref, environment }, signal))
      if (typeof allowed !== 'boolean') throw new ReadError()
      return [environment, allowed ? 'allowed' : 'denied'] as const
    } catch (error) {
      signal.throwIfAborted()
      return [environment, failure(error).state === 'denied' ? 'denied' : 'unavailable'] as const
    }
  })))
}

export function permitted(access: ReleaseAccess) {
  return [...access.keys()].filter(name => access.get(name) === 'allowed')
}

export function requireAccess(access: ReleaseAccess, environment: string) {
  const decision = access.get(environment)
  if (decision !== 'allowed') throw new ReadError(decision ?? 'denied')
}

export function resultData(value: unknown) {
  const result = fields(value)
  if (result.success !== true || !result.data) throw new ReadError()
  return fields(result.data)
}

export function condition(raw: unknown) {
  const { type, reason, status, observedGeneration, lastTransitionTime } = fields(raw)
  const code = (value: unknown) => typeof value === 'string' && /^[A-Za-z][A-Za-z0-9_]{0,79}$/.test(value) ? value : undefined
  return {
    type: code(type), status: code(status), reason: code(reason),
    observedGeneration: Number.isSafeInteger(observedGeneration) ? observedGeneration : undefined,
    lastTransitionTime: timestamp(lastTransitionTime),
  }
}

function routes(row: Fields) {
  return array(row.endpoints).flatMap(raw => {
    const { name, externalURLs } = fields(raw)
    if (!identifier(name)) return []
    return Object.values(fields(externalURLs)).flatMap(url => {
      const { host, scheme, port, path } = fields(url)
      if (scheme !== appsGateway.scheme || port !== appsGateway.port ||
          host !== `${row.environment}-${row.namespaceName}${appsGateway.suffix}` ||
          path !== `/${row.componentName}-${name}`) return []
      return [{ endpoint: name, scheme, host, port, prefix: path, releaseName: row.releaseName }]
    })
  })
}

// Compare literal overrides in memory. A secret reference or an ambiguous key makes
// the comparison inconclusive. Neither values nor their hashes leave this function.
function overrides(row: Fields) {
  const env = fields(fields(row.workloadOverrides).container).env
  if (!Array.isArray(env) || env.length > 128) return undefined
  const values = new Map<string, string>()
  for (const item of env) {
    const { key, value, valueFrom } = fields(item)
    if (typeof key !== 'string' || !/^[A-Za-z_][A-Za-z0-9_]{0,79}$/.test(key) ||
        valueFrom || typeof value !== 'string' || values.has(key)) return undefined
    values.set(key, value)
  }
  return values
}

export async function bindings(read: Read, id: ServiceId, access: ReleaseAccess, signal: AbortSignal): Promise<Binding[]> {
  if (!permitted(access).length) throw new ReadError([...access.values()].includes('unavailable') ? 'unavailable' : 'denied')
  const response = resultData(await read('release-bindings', selector(id), signal))
  if (!Array.isArray(response.items) || response.items.length > 100) throw new ReadError()
  const settings = new Map<string, Map<string, string>>()
  const items = new Map<string, Binding>()
  for (const item of response.items) {
    const raw = fields(item)
    const { name, releaseName = '', environment, namespaceName, projectName, componentName } = raw
    if (identifier(environment) && access.get(environment) !== 'allowed') continue
    if (!identifier(namespaceName) || !identifier(projectName) || !identifier(componentName) ||
        !identifier(environment)) throw new ReadError()
    if (namespaceName !== id.namespace || projectName !== id.project || componentName !== id.component) continue
    if (!identifier(name) || (releaseName !== '' && !identifier(releaseName)) || items.has(environment)) throw new ReadError()
    const values = releaseName && overrides(raw)
    if (values) settings.set(environment, values)
    items.set(environment, {
      name, releaseName, environment, configurationChanges: {},
      lastSpecUpdateTime: timestamp(raw.lastSpecUpdateTime),
      updated: timestamp(raw.lastSpecUpdateTime) ?? timestamp(raw.createdAt),
      state: !releaseName ? 'Pending' : raw.statusReason === 'ReadyWithSuspendedResources' ? 'Suspended'
        : raw.status === 'Ready' || raw.status === 'Failed' ? raw.status
        : raw.status === 'NotReady' ? 'Not ready' : 'Unknown',
      conditions: array(raw.conditions).map(condition), routes: releaseName ? routes(raw) : [],
    })
  }
  for (const [from, a] of settings) {
    for (const [to, b] of settings) {
      if (from === to) continue
      const keys = new Set([...a.keys(), ...b.keys()])
      items.get(from)!.configurationChanges[to] = {
        releaseName: items.get(to)!.releaseName,
        settings: [...keys].filter(key => a.get(key) !== b.get(key)).sort(),
      }
    }
  }
  return [...items.values()]
}

export function asResource(binding: Binding, scope: PortalContext) {
  return {
    metadata: { namespace: scope.namespace, name: binding.name },
    spec: {
      owner: { projectName: scope.project, componentName: scope.component },
      environment: scope.environment, releaseName: binding.releaseName,
    },
    status: { conditions: binding.conditions, lastSpecUpdateTime: binding.lastSpecUpdateTime },
    configurationChanges: binding.configurationChanges,
  }
}
