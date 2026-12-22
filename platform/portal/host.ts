import { array, failure, fields, identifier, ReadError, timestamp, type Read } from './access'
import { asResource, bindings, requireAccess, resultData, selector, type Binding, type ReleaseAccess } from './bindings'
import { entries, environments, providedBy, visibleService, type Directory, type Entry } from './catalogue'
import type { PortalContext, PortalHost, PortalSource } from './contract'
import { linkedResource, resourceEvents, resourceTree, servingRoutes } from './resources'
import { destinations, type NativeLinks } from './routes'
import type { Registry } from './registry'

function catalogueRecord(entry: Entry, owner?: string) {
  return {
    kind: entry.kind === 'api' ? 'API' : entry.kind[0].toUpperCase() + entry.kind.slice(1),
    metadata: {
      name: entry.name, namespace: entry.namespace,
      annotations: {
        'openchoreo.io/namespace': entry.namespace,
        ...(entry.kind === 'component' && { 'openchoreo.io/component': entry.name }),
        ...(entry.project && { 'openchoreo.io/project': entry.project }),
        ...(entry.repository && { 'github.com/project-slug': entry.repository }),
        ...(entry.endpoint && { 'openchoreo.io/endpoint-name': entry.endpoint }),
      },
    },
    spec: { owner, system: entry.project },
  }
}

function catalogue(directory: Directory, service: Entry) {
  const owner = entries(directory.group).find(item => item.ref === service.owner)
  const project = entries(directory.system).find(item =>
    item.namespace === service.namespace && item.name === service.project)
  return {
    component: catalogueRecord(service, owner?.ref),
    owner: owner && catalogueRecord(owner),
    project: project && catalogueRecord(project),
    apis: entries(directory.api).filter(api => providedBy(api, service)).map(api => catalogueRecord(api)),
  }
}

export async function readComponent(read: Read, scope: PortalContext, signal: AbortSignal, visibleOwner?: string) {
  const data = resultData(await read('platform-resource/definition', {
    kind: 'components', resourceName: scope.component, namespaceName: scope.namespace,
  }, signal))
  const { name, namespace, annotations } = fields(data.metadata)
  const { owner, componentType } = fields(data.spec)
  if (name !== scope.component || namespace !== scope.namespace ||
      fields(owner).projectName !== scope.project) throw new ReadError()
  const slug = fields(annotations)['github.com/project-slug']
  const group = fields(annotations)['backstage.io/owner']
  const type = fields(componentType).name
  return {
    metadata: { name, namespace, annotations: {
      ...(typeof slug === 'string' && /^[\w.-]+\/[\w.-]+$/.test(slug) && { 'github.com/project-slug': slug }),
      ...(group === visibleOwner && typeof group === 'string' && /^group:default\/team-[a-z0-9-]+$/.test(group) && { 'backstage.io/owner': group }),
    } },
    spec: {
      owner: { projectName: scope.project },
      componentType: { name: typeof type === 'string' && /^[a-z0-9/-]{1,128}$/.test(type) ? type : undefined },
    },
  }
}

function workloadData(value: unknown) {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new ReadError()
  const body = fields(value)
  if (body.endpoints !== undefined && (!body.endpoints || typeof body.endpoints !== 'object' ||
      Array.isArray(body.endpoints))) throw new ReadError()
  const { image } = fields(body.container)
  const { repository, commit, authoredAt } = fields(body.source)
  const endpoints = Object.fromEntries(Object.entries(fields(body.endpoints)).flatMap(([key, raw]) => {
    if (!identifier(key)) throw new ReadError()
    const { type, port, basePath, schema, visibility } = fields(raw)
    const { content, type: schemaType } = fields(schema)
    if (schema && (typeof content !== 'string' || !content || content.length > 512_000)) throw new ReadError()
    return [[key, {
      type: typeof type === 'string' && /^[a-zA-Z]+$/.test(type) ? type : undefined,
      port: typeof port === 'number' ? port : undefined,
      basePath: typeof basePath === 'string' && /^\/[\w/-]{0,255}$/.test(basePath) ? basePath : undefined,
      visibility: array(visibility).filter(identifier),
      schema: typeof content === 'string' ?
        { type: typeof schemaType === 'string' ? schemaType : undefined, content } : undefined,
    }]]
  }))
  const dependencies = array(fields(body.dependencies).endpoints).map(raw => {
    const { name, component, project, visibility } = fields(raw)
    return { name, component, project, visibility }
  }).filter(item => identifier(item.name) && identifier(item.component) &&
    (item.project === undefined || identifier(item.project)) && identifier(item.visibility))
  return {
    endpoints, dependencies: { endpoints: dependencies },
    container: { image: typeof image === 'string' && /^[\w./:-]+(?:@sha256:[a-f0-9]{64})?$/.test(image) ? image : undefined },
    source: {
      repository: typeof repository === 'string' && /^https:\/\/github\.com\/[\w.-]+\/[\w.-]+$/.test(repository) ? repository : undefined,
      commit: typeof commit === 'string' && /^[a-f0-9]{40}$/.test(commit) ? commit : undefined,
      authoredAt: timestamp(authoredAt),
    },
  }
}

function projectWorkload(raw: unknown, scope: PortalContext, binding?: Binding) {
  const { metadata, spec } = fields(raw)
  const { namespace, name } = fields(metadata)
  const { componentName, projectName } = fields(fields(spec).owner)
  if (namespace !== scope.namespace || !identifier(name) || componentName !== scope.component ||
      projectName !== scope.project || (binding && binding.releaseName !== name)) throw new ReadError()
  const owner = { componentName, projectName }
  const data = workloadData(binding ? fields(spec).workload : spec)
  return { metadata: { namespace, name }, spec: binding ? { owner, workload: data } : { owner, ...data } }
}

// A host is short-lived and tied to a single authenticated selection. Cross-environment
// comparison is allowed only for this component and the caller's visible environments.
export function createHost(read: Read, directory: Directory, registry: Registry, selected: PortalContext,
                           access: ReleaseAccess, links: NativeLinks = {}): PortalHost {
  const service = visibleService(directory, selected)
  const allowed = service ? environments(directory, service) : []
  // Share the initial snapshot only within one module load. A new selection,
  // account, retry or AbortSignal always starts with fresh bindings.
  type Snapshot = {
    bindings: Promise<Binding[]>
    trees: Map<string, ReturnType<typeof resourceTree>>
  }
  const loads = new WeakMap<AbortSignal, Snapshot>()

  async function verifiedTree(scope: PortalContext, binding: Binding, signal: AbortSignal) {
    const tree = await resourceTree(read, scope, binding, signal)
    const latest = await bindings(read, scope, access, signal)
    if (!latest.some(row => row.name === binding.name && row.releaseName === binding.releaseName &&
        row.environment === scope.environment && row.lastSpecUpdateTime === binding.lastSpecUpdateTime)) throw new ReadError()
    return tree
  }

  async function sourceData(source: PortalSource, scope: PortalContext, signal: AbortSignal) {
    if (!service || scope.namespace !== selected.namespace || scope.project !== selected.project ||
        scope.component !== selected.component || !allowed.includes(scope.environment)) throw new ReadError('denied')
    requireAccess(access, scope.environment)
    if (source === 'catalogue') return catalogue(directory, service)
    if (source === 'component') {
      const group = entries(directory.group).find(item => item.ref === service.owner)
      return readComponent(read, scope, signal, group?.ref)
    }
    if (source === 'workload') return projectWorkload(await read('workload', selector(scope), signal), scope)
    if (source === 'builds' || source === 'history' || source === 'metrics') throw new ReadError()

    let load = loads.get(signal)
    if (!load) {
      load = { bindings: bindings(read, scope, access, signal), trees: new Map() }
      loads.set(signal, load)
    }
    const all = await load.bindings
    const binding = all.find(item => item.environment === scope.environment)
    if (!binding) throw new ReadError('empty')
    if (!binding.releaseName) throw new ReadError()
    if (source === 'binding') return asResource(binding, scope)
    if (source === 'route' && binding.routes.length) return binding.routes
    if (source === 'release') {
      const raw = resultData(await read('component-release', {
        namespaceName: scope.namespace, releaseName: binding.releaseName,
      }, signal))
      return projectWorkload(raw, scope, binding)
    }
    let pending = load.trees.get(scope.environment)
    if (!pending) {
      pending = verifiedTree(scope, binding, signal)
      load.trees.set(scope.environment, pending)
    }
    const tree = await pending
    if (source === 'tree') return tree
    if (source === 'route') return servingRoutes(tree, scope)
    if (source === 'events') return resourceEvents(read, scope, tree, signal)
    return linkedResource(tree, source)
  }

  return {
    href: destinations(directory, registry, selected, access, links),
    async read(source, scope, signal) {
      try {
        signal.throwIfAborted()
        const data = await sourceData(source, scope, signal)
        signal.throwIfAborted()
        if (Array.isArray(data) && !data.length) return { state: 'empty' }
        return { state: 'ready', data, observedAt: new Date().toISOString() }
      } catch (error) {
        signal.throwIfAborted()
        return failure(error)
      }
    },
  }
}
