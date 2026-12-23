import { array, failure, fields, identifier, ReadError, timestamp, type Read } from './access'
import { asResource, bindings, releaseAccess, requireAccess, resultData, selector, type Binding, type ReleaseAccess } from './bindings'
import { entries, environments, providedBy, visibleService, type Directory, type Entry } from './catalogue'
import type { PortalContext, PortalHost, PortalSource } from './contract'
import { sourceFile } from './monorepo'
import { readBuilds, readHistory } from './evidence'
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
        ...(entry.repository !== undefined && { 'github.com/project-slug': entry.repository }),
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
  const file = sourceFile(slug, fields(annotations)['backstage.io/source-location'])
  const group = fields(annotations)['backstage.io/owner']
  const type = fields(componentType).name
  return {
    metadata: { name, namespace, annotations: {
      ...(slug !== undefined && {
        'github.com/project-slug': typeof slug === 'string' && /^[\w.-]+\/[\w.-]+$/.test(slug) ? slug : null,
      }),
      ...(file && { 'backstage.io/source-location': 'url:' + file.href }),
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
      basePath: basePath === undefined ? undefined :
        typeof basePath === 'string' && /^\/[\w./-]{0,255}$/.test(basePath) &&
        !basePath.includes('//') && !basePath.split('/').some(part => part === '.' || part === '..') ? basePath : null,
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
  const resources = array(fields(body.dependencies).resources).flatMap(item => {
    const { ref } = fields(item)
    return identifier(ref) ? [{ ref }] : []
  })
  return {
    endpoints, dependencies: { endpoints: dependencies, resources },
    container: { image: typeof image === 'string' && /^[\w./:-]+(?:@sha256:[a-f0-9]{64})?$/.test(image) ? image : undefined },
    source: {
      repository: repository === undefined ? undefined :
        typeof repository === 'string' && /^https:\/\/github\.com\/[\w.-]+\/[\w.-]+$/.test(repository) ? repository : null,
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
                           initial: ReleaseAccess, links: NativeLinks = {}, invalidate?: () => void): PortalHost {
  const service = visibleService(directory, selected)
  const allowed = service ? environments(directory, service) : []
  // Share the initial snapshot only within one module load. A new selection,
  // account, retry or AbortSignal always starts with fresh bindings.
  type Snapshot = {
    bindings: Promise<Binding[]>
    trees: Map<string, ReturnType<typeof resourceTree>>
  }
  let loads = new WeakMap<AbortSignal, Snapshot>()
  // Some consumers give each source its own cancellation signal. Preserve the
  // explicit binding across those requests until the next component refresh.
  let selection = new Map<string, Binding>()
  let access = initial
  let started = false
  let rechecking: Promise<void> | undefined

  // The page verifies permissions on entry. A module's Refresh starts a new
  // component load without necessarily unmounting the page. Repeat all decisions
  // before using a broad list of bindings and rebuild the selector if they change.
  async function recheck(item: Entry, signal: AbortSignal) {
    const current = selection
    const decisions = await releaseAccess(read, directory, item, signal)
    signal.throwIfAborted()
    if (selection !== current) throw new ReadError()
    const changed = allowed.some(name => decisions.get(name) !== access.get(name))
    access = decisions
    if (changed) invalidate?.()
  }

  function sameBinding(a: Binding, b: Binding) {
    return a.name === b.name && a.releaseName === b.releaseName && a.environment === b.environment &&
      a.lastSpecUpdateTime === b.lastSpecUpdateTime
  }

  async function verifiedTree(scope: PortalContext, binding: Binding, signal: AbortSignal) {
    const tree = await resourceTree(read, scope, binding, signal)
    const latest = await bindings(read, scope, access, signal)
    if (!latest.some(row => row.conditions.length && sameBinding(row, binding))) throw new ReadError()
    return tree
  }

  async function sourceData(source: PortalSource, scope: PortalContext, signal: AbortSignal) {
    if (!service || scope.namespace !== selected.namespace || scope.project !== selected.project ||
        scope.component !== selected.component || !allowed.includes(scope.environment)) throw new ReadError('denied')
    if (source === 'component' && scope.environment === selected.environment) {
      selection = new Map()
      loads = new WeakMap()
      rechecking = started ? recheck(service, signal) : undefined
      started = true
    }
    const current = selection
    if (rechecking) await rechecking
    signal.throwIfAborted()
    if (selection !== current) throw new ReadError()
    requireAccess(access, scope.environment)
    if (source === 'catalogue') return catalogue(directory, service)
    if (source === 'component') {
      const group = entries(directory.group).find(item => item.ref === service.owner)
      return readComponent(read, scope, signal, group?.ref)
    }
    if (source === 'workload') return projectWorkload(await read('workload', selector(scope), signal), scope)
    // Observer exposes service usage, without a revision-scoped request series.
    if (source === 'requests') throw new ReadError()
    if (source === 'metrics') {
      if (scope.environment !== selected.environment || !links.metrics) throw new ReadError('denied')
      return read('metrics', { ...scope }, signal)
    }

    const pins = selection
    let load = loads.get(signal)
    if (!load) {
      load = { bindings: bindings(read, scope, access, signal), trees: new Map() }
      loads.set(signal, load)
    }
    const all = await load.bindings
    signal.throwIfAborted()
    if (selection !== pins) throw new ReadError()
    const binding = all.find(item => item.environment === scope.environment)
    const pin = pins.get(scope.environment)
    if (pin && (!binding || !sameBinding(binding, pin))) throw new ReadError()
    if (!binding) throw new ReadError('empty')
    if (!binding.releaseName) throw new ReadError()
    pins.set(scope.environment, binding)
    if (source === 'binding') return asResource(binding, scope)
    const boundRelease = async () => {
      const raw = resultData(await read('component-release', {
        namespaceName: scope.namespace, releaseName: binding.releaseName,
      }, signal))
      return projectWorkload(raw, scope, binding)
    }
    const publicEvidence = async () => {
      if (!binding.conditions.length) throw new ReadError()
      const [component, release] = await Promise.all([readComponent(read, scope, signal), boundRelease()])
      signal.throwIfAborted()
      if (selection !== pins) throw new ReadError()
      return { component, catalogueRepository: service.repository, release }
    }
    if (source === 'history') return readHistory(read, scope, binding, signal, publicEvidence)
    // The release name is explicit even before reconciliation. Old rendered
    // objects, events and endpoints cannot be attributed to that new release.
    if (source !== 'release' && !binding.conditions.length) throw new ReadError()
    if (source === 'route' && binding.state !== 'Ready' && binding.state !== 'Suspended') throw new ReadError()
    if (source === 'route' && binding.routes.length) return binding.routes
    if (source === 'release') return boundRelease()
    if (source === 'builds') {
      const { component, catalogueRepository, release } = await publicEvidence()
      return readBuilds(scope, component, catalogueRepository, release, signal)
    }
    let pending = load.trees.get(scope.environment)
    if (!pending) {
      pending = verifiedTree(scope, binding, signal)
      load.trees.set(scope.environment, pending)
    }
    const snapshot = await pending
    const { tree } = snapshot
    if (source === 'tree') return tree
    if (source === 'route') return servingRoutes(tree, scope)
    if (source === 'events') return resourceEvents(read, scope, snapshot, signal)
    return linkedResource(tree, source)
  }

  return {
    href: (view, scope) => destinations(directory, registry, selected, access, links)(view, scope),
    async read(source, scope, signal) {
      try {
        signal.throwIfAborted()
        const pending = sourceData(source, scope, signal)
        const current = selection
        const data = await pending
        signal.throwIfAborted()
        if (selection !== current) throw new ReadError()
        if (Array.isArray(data) && !data.length) return { state: 'empty' }
        return { state: 'ready', data, observedAt: new Date().toISOString() }
      } catch (error) {
        signal.throwIfAborted()
        return failure(error)
      }
    },
  }
}
