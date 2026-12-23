import { array, failure, fields, identifier, ReadError, type Read, type Reading } from './access'
import type { PortalContext } from './contract'

export const kinds = ['group', 'system', 'component', 'api', 'environment'] as const
export type Kind = typeof kinds[number]
export type Entry = {
  kind: Kind
  ref: string
  namespace: string
  name: string
  title: string
  description?: string
  project?: string
  owner?: string
  provides: string[]
  providers: string[]
  message?: { sender: string, receiver?: string }
  consumes?: string[]
  dependsOn?: string[]
  dependencyOf?: string[]
  endpoint?: string
  repository?: string | null
}
export type Directory = Record<Kind, Reading<Entry[]>>

export function entries(list: Reading<Entry[]>): Entry[] {
  return 'data' in list ? list.data : []
}

export function canonical(kind: Kind, namespace: string, name: string) {
  return `${kind}:${namespace}/${name}`
}

function reference(value: unknown, kind: Kind, defaultNamespace: string) {
  if (typeof value !== 'string') return undefined
  const ref = value.toLowerCase()
  if (ref.includes(':') && !ref.startsWith(`${kind}:`)) return undefined
  const path = ref.replace(`${kind}:`, '')
  const [namespace, name, extra] = path.includes('/') ? path.split('/') : [defaultNamespace, path]
  if (extra !== undefined || !identifier(namespace) || !identifier(name)) return undefined
  return canonical(kind, namespace, name)
}

export function teamName(value: string) {
  return value.length >= 2 && value.length <= 24 && /^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$/.test(value)
}

export function managedGroup(input: unknown) {
  const { kind, metadata, spec } = fields(input)
  const { name, namespace } = fields(metadata)
  return typeof kind === 'string' && kind.toLowerCase() === 'group' && fields(spec).type === 'team' &&
    (namespace ?? 'default') === 'default' && typeof name === 'string' &&
    name.startsWith('team-') && teamName(name.slice(5))
}

export function label(name: string) {
  return name.split('-').map(word => word.charAt(0).toUpperCase() + word.slice(1)).join(' ')
}

function summary(value: unknown, limit: number) {
  if (typeof value !== 'string' || !value.trim()) return undefined
  return value.trim().replace(/\s+/g, ' ').slice(0, limit)
}

export function isReceiptApi(input: unknown) {
  const { kind, metadata, spec } = fields(input)
  const { namespace, name, labels, annotations } = fields(metadata)
  return typeof kind === 'string' && kind.toLowerCase() === 'api' &&
    namespace === 'team-payments' && name === 'payment-receipts' && fields(spec).type === 'asyncapi' &&
    fields(labels)['oss-platform.dev/contract'] === name &&
    fields(annotations)['backstage.io/managed-by-location'] === 'provider:OpenChoreoEntityProvider'
}

// Keep a small projection. In particular Group membership, definitions and arbitrary
// annotations never enter the directory, stored preferences or feature props.
export function entry(input: unknown, expected: Kind): Entry | undefined {
  const entity = fields(input)
  const metadata = fields(entity.metadata)
  const annotations = fields(metadata.annotations)
  const spec = fields(entity.spec)
  const namespace = metadata.namespace ?? 'default'
  const name = metadata.name
  if (typeof entity.kind !== 'string' || entity.kind.toLowerCase() !== expected ||
      !identifier(namespace) || !identifier(name) || annotations['backstage.io/orphan'] === 'true' ||
      annotations['openchoreo.io/deletion-timestamp']) return undefined
  const ref = canonical(expected, namespace, name)
  if (expected === 'group') {
    return managedGroup(entity)
      ? { kind: expected, namespace, name, ref, title: label(name.slice(5)), providers: [], provides: [] }
      : undefined
  }
  const receipt = isReceiptApi(entity)
  if ((!receipt && fields(metadata.labels)['openchoreo.io/managed'] !== 'true') ||
      (annotations['openchoreo.io/namespace'] ?? namespace) !== namespace) return undefined
  const targets = (type: string) => array(entity.relations).map(fields)
    .filter(relation => relation.type === type).map(relation => relation.targetRef)
  const owners = new Set([...targets('ownedBy'), spec.owner].filter(Boolean)
    .map(owner => reference(owner, 'group', 'default')))
  const owner = owners.size === 1 ? [...owners][0] : undefined
  const project = annotations['openchoreo.io/project'] ?? spec.system
  const system = reference(spec.system, 'system', namespace)
  const projectName = reference(project, 'system', namespace)?.split('/')[1]
  if ((expected === 'component' || expected === 'api') &&
      (!projectName || (spec.system && system !== canonical('system', namespace, projectName)) ||
       reference(project, 'system', namespace) !== canonical('system', namespace, projectName))) return undefined
  if (expected === 'component' && (annotations['openchoreo.io/component'] ?? name) !== name) return undefined
  if (expected === 'system' && (annotations['openchoreo.io/project-id'] ?? name) !== name) return undefined
  const providers = [annotations['openchoreo.io/component'], ...targets('apiProvidedBy')]
    .filter(Boolean).map(target => reference(target, 'component', namespace))
  if (expected === 'api' && providers.includes(undefined)) return undefined
  const provides = [...array(spec.providesApis), ...targets('providesApi')]
    .map(target => reference(target, 'api', namespace)).filter((target): target is string => !!target)
  const endpoint = annotations['openchoreo.io/endpoint-name']
  const repository = annotations['github.com/project-slug']
  let message: Entry['message']
  if (receipt) {
    // One reviewed exception to the managed-entity filter, with no endpoint.
    const senders = targets('apiProvidedBy')
    const receivers = targets('apiConsumedBy')
    const sender = reference(senders[0], 'component', namespace)
    const receiver = reference(receivers[0], 'component', namespace)
    if (annotations['openchoreo.io/component'] !== 'receipt-publisher' ||
        owner !== 'group:default/team-payments' || projectName !== 'payments' ||
        endpoint !== undefined || !sender || senders.length !== 1 || providers.some(ref => ref !== sender)) return
    message = { sender, receiver: receivers.length === 1 && receiver === 'component:team-payments/receipt-worker' ? receiver : undefined }
  }
  const related = (type: string, kind: Kind) => targets(type).map(value => reference(value, kind, namespace))
    .filter((target): target is string => !!target)
  return {
    kind: expected, namespace, name, ref, owner, project: projectName, provides, message,
    ...(expected === 'component' && {
      consumes: related('consumesApi', 'api'), dependsOn: related('dependsOn', 'component'),
      dependencyOf: related('dependencyOf', 'component'),
    }),
    providers: providers.filter((target): target is string => !!target),
    title: summary(metadata.title, 100) ?? name,
    description: metadata.description === name ? undefined : summary(metadata.description, 200),
    endpoint: identifier(endpoint) ? endpoint : undefined,
    repository: repository === undefined ? undefined :
      typeof repository === 'string' && /^[a-zA-Z0-9-]+\/[a-zA-Z0-9_.-]+$/.test(repository) ? repository : null,
  }
}

export function providedBy(api: Entry, service: Entry) {
  return api.kind === 'api' && service.kind === 'component' &&
    api.namespace === service.namespace && api.project === service.project &&
    api.providers.every(ref => ref === service.ref) &&
    (!api.message || service.owner === api.owner && service.provides.includes(api.ref)) &&
    (api.providers.includes(service.ref) || service.provides.includes(api.ref))
}

// Only use both ends of the declared relationships. In particular a missing
// receiver cannot be inferred by reversing the sender's AsyncAPI operation.
export function receiptGraph(directory: Directory, selected?: Entry) {
  const api = entries(directory.api).find(item => item.message)
  if (!api?.message) return
  const components = entries(directory.component)
  const sender = components.find(item => providedBy(api, item))
  if (!sender) return
  const receiver = components.find(item => item.ref === api.message?.receiver && item.owner === api.owner &&
    item.namespace === api.namespace && item.project === api.project && item.consumes?.includes(api.ref))
  if (selected && selected.ref !== sender.ref && selected.ref !== receiver?.ref) return
  const depends = (client: Entry, service: Entry) =>
    client.dependsOn?.includes(service.ref) && service.dependencyOf?.includes(client.ref)
  const broker = components.find(item => item.ref === 'component:team-platform/receipt-queue' &&
    item.project === 'platform' && item.owner === 'group:default/team-platform' &&
    depends(sender, item) && (!receiver || depends(receiver, item)))
  return { api, sender, receiver, broker }
}

export function visibleService(directory: Directory, context: PortalContext) {
  const { namespace, project, component } = context
  return entries(directory.component).find(service =>
    service.namespace === namespace && service.name === component && service.project === project)
}

export function environments(directory: Directory, service: Entry) {
  return entries(directory.environment).filter(env => env.namespace === service.namespace)
    .map(env => env.name).sort((a, b) => {
      const order: Record<string, number> = { development: 1, staging: 2, production: 3 }
      return (order[a] ?? 4) - (order[b] ?? 4) || a.localeCompare(b)
    })
}

export async function listing(read: Read, kind: Kind, signal: AbortSignal): Promise<Reading<Entry[]>> {
  const fieldsWanted = ['kind', 'metadata.name', 'metadata.namespace', 'metadata.annotations', 'spec.type']
  if (kind !== 'group') fieldsWanted.push('metadata.title', 'metadata.description', 'metadata.labels',
    'spec.owner', 'spec.system', 'spec.providesApis', 'relations')
  const items = new Map<string, Entry>()
  let cursor: string | undefined
  try {
    for (let page = 0; page < 10; page++) {
      const result = fields(await read('entities/by-query', {
        ...(cursor ? { cursor } : { filter: `kind=${kind}` }), limit: '200', fields: fieldsWanted.join(','),
      }, signal))
      signal.throwIfAborted()
      if (!Array.isArray(result.items) || result.items.length > 200 || !result.pageInfo ||
          typeof result.pageInfo !== 'object' || Array.isArray(result.pageInfo)) throw new ReadError()
      for (const raw of result.items) {
        const item = entry(raw, kind)
        if (item) {
          const existing = items.get(item.ref)
          if (existing && JSON.stringify(existing) !== JSON.stringify(item)) throw new ReadError()
          items.set(item.ref, item)
        } else {
          const { annotations, labels } = fields(fields(raw).metadata)
          // An invalid managed row is not evidence of a team with no services.
          if (fields(labels)['openchoreo.io/managed'] === 'true' &&
              fields(annotations)['backstage.io/orphan'] !== 'true' &&
              !fields(annotations)['openchoreo.io/deletion-timestamp']) throw new ReadError()
        }
      }
      const next = fields(result.pageInfo).nextCursor
      if (next === undefined || next === null) {
        const data = [...items.values()].sort((a, b) => a.title.localeCompare(b.title))
        return data.length ? { state: 'ready', data, observedAt: new Date().toISOString() } : { state: 'empty' }
      }
      if (typeof next !== 'string' || !next || next === cursor || next.length > 4096) throw new ReadError()
      cursor = next
    }
    throw new ReadError()
  } catch (error) {
    signal.throwIfAborted()
    return failure(error)
  }
}
