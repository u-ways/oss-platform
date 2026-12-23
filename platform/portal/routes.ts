import type { PortalContext, PortalHost, PortalView } from './contract'
import { identifier } from './access'
import type { ReleaseAccess } from './bindings'
import { entries, environments, providedBy, visibleService, type Directory, type Entry } from './catalogue'
import type { Registry } from './registry'

export const viewNames: Record<PortalView, string> = {
  service: 'Overview', compare: 'Compare releases', api: 'API examples', history: 'History',
  diagnostics: 'Diagnostics', canary: 'Canary', architecture: 'Architecture',
}

export const viewList = Object.keys(viewNames) as PortalView[]
export type NativeLinks = { logs?: boolean, events?: boolean, metrics?: boolean }

export function entityPath(entity: Entry) {
  return `/catalog/${entity.namespace}/${entity.kind}/${entity.name}`
}

export function scopeOf(service: Entry, environment: string): PortalContext {
  return { namespace: service.namespace, project: service.project!, component: service.name, environment }
}

export function workPath(view: PortalView, scope: PortalContext) {
  const { namespace, project, component, environment } = scope
  return `/work?${new URLSearchParams({ namespace, project, component, environment, view })}`
}

export function parseWork(search: string) {
  const query = new URLSearchParams(search)
  const [namespace, project, component, environment, target] = ['namespace', 'project', 'component', 'environment', 'view']
    .map(key => query.getAll(key).length === 1 ? query.get(key) : null)
  const view = viewList.find(item => item === target)
  if (query.size !== 5 || !view || !identifier(namespace) || !identifier(project) ||
      !identifier(component) || !identifier(environment)) return undefined
  return { view, context: { namespace, project, component, environment } }
}

export function servicePath(registry: Registry, service: Entry, environment?: string) {
  if (!environment || !service.project) return entityPath(service)
  return registry.service ? workPath('service', scopeOf(service, environment)) :
    `${entityPath(service)}/environments/release/${environment}`
}

export function destinations(directory: Directory, registry: Registry, selected: PortalContext,
                             access: ReleaseAccess, links: NativeLinks): PortalHost['href'] {
  return (view, scope) => {
    const service = visibleService(directory, scope)
    if (!service || access.get(scope.environment) !== 'allowed' ||
        scope.namespace !== selected.namespace || scope.project !== selected.project ||
        scope.component !== selected.component || !environments(directory, service).includes(scope.environment)) return undefined
    if (view === 'owner') {
      const team = entries(directory.group).find(item => item.ref === service.owner)
      return team && entityPath(team)
    }
    if (view === 'definition') {
      const apis = entries(directory.api).filter(api => !api.message && providedBy(api, service))
      const matches = apis.length === 1 ? apis : apis.filter(api => api.endpoint === 'http')
      const chosen = matches.length === 1 ? matches[0] : undefined
      return chosen && `${entityPath(chosen)}/definition`
    }
    if (view === 'logs' || view === 'events' || view === 'metrics') {
      if (!links[view] || scope.environment !== selected.environment) return undefined
      const tab = view === 'metrics' ? 'metrics' : `runtime-${view}`
      return `${entityPath(service)}/${tab}?env=${scope.environment}&timeRange=10m`
    }
    return viewList.includes(view) && registry[view] ? workPath(view, scope) : undefined
  }
}
