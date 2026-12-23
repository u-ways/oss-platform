import { useEffect, useState, type ReactNode } from 'react'
import { array, fields, identifier } from './access'
import { releaseAccess } from './bindings'
import { entries, entry, providedBy } from './catalogue'
import { appsGateway } from './gateway'
import { createHost } from './host'
import { entityPath, scopeOf } from './routes'
import { TestTarget } from './Snippet'
import type { PageData } from './session'

type Selection = Pick<PageData, 'directory' | 'read' | 'registry'> & { entity: unknown }

// Use the same signed-in release and gateway evidence as the service page.
// Neither a link's environment nor a server supplied by the contract is a target.
export async function developmentTarget({ directory, entity, read, registry }: Selection, signal: AbortSignal) {
  const selected = entry(entity, 'api')
  if (!selected?.endpoint || selected.message || directory.api.state !== 'ready' ||
      directory.component.state !== 'ready' || directory.environment.state !== 'ready') return
  const api = entries(directory.api).find(row => row.ref === selected.ref)
  if (!api || api.endpoint !== selected.endpoint) return
  const providers = entries(directory.component).filter(row => providedBy(api, row) && providedBy(selected, row))
  if (providers.length !== 1) return

  const [service] = providers
  const scope = scopeOf(service, 'development')
  const environment = { ...directory.environment, data: directory.environment.data.filter(row =>
    row.namespace === scope.namespace && row.name === scope.environment) }
  if (environment.data.length !== 1) return
  const development = { ...directory, environment }
  const access = await releaseAccess(read, development, service, signal)
  const host = createHost(read, development, registry, scope, access)
  if ((await host.read('component', scope, signal)).state !== 'ready') return
  const [release, routes] = await Promise.all([host.read('release', scope, signal), host.read('route', scope, signal)])
  if (release.state !== 'ready' || routes.state !== 'ready') return

  const workload = fields(fields(fields(release.data).spec).workload)
  const endpoint = fields(fields(workload.endpoints)[selected.endpoint])
  const kind = fields(fields(entity).spec).type
  const schema = fields(endpoint.schema).type
  if (!array(endpoint.visibility).includes('external') ||
      !(kind === 'openapi' && endpoint.type === 'HTTP' ||
        kind === 'graphql' && (endpoint.type === 'GraphQL' || endpoint.type === 'HTTP')) ||
      typeof schema !== 'string' || schema.toLowerCase() !== kind) return
  const matches = array(routes.data).map(fields).filter(route => route.endpoint === selected.endpoint)
  const { scheme, port, suffix } = appsGateway
  const hostname = `development-${scope.namespace}${suffix}`
  const prefix = `/${scope.component}-${selected.endpoint}`
  const [route] = matches
  if (matches.length !== 1 || route.host !== hostname || route.port !== port || route.scheme !== scheme ||
      route.prefix !== prefix || !identifier(route.releaseName) || route.releaseName !== fields(fields(release.data).metadata).name) return
  return {
    url: `${scheme}://${hostname}:${port}${prefix}`,
    service: scope.component, endpoint: selected.endpoint, release: route.releaseName,
  }
}

export function DevelopmentConsole({ directory, entity, read, registry, retry, children }: Selection & {
  retry(): void, children(url: string): ReactNode
}) {
  const [target, setTarget] = useState<{ entity: unknown, data: Awaited<ReturnType<typeof developmentTarget>> }>()
  const loading = [directory.api, directory.component, directory.environment].some(list => list.state === 'loading')
  useEffect(() => {
    if (loading) return
    const controller = new AbortController()
    developmentTarget({ directory, entity, read, registry }, controller.signal)
      .catch(() => undefined)
      .then(data => { if (!controller.signal.aborted) setTarget({ entity, data }) })
    return () => controller.abort()
  }, [loading, directory, entity, read, registry])

  if (loading || !target || target.entity !== entity) return <p role="status">Checking the development endpoint…</p>
  if (!target.data) return <section className="osp-card">
    <p role="status">Try Out needs a verified public development endpoint. You can still read the Definition tab.</p>
    <button type="button" className="osp-button" onClick={retry}>Try again</button>
  </section>
  const api = entry(entity, 'api')!
  const { url, service, endpoint, release } = target.data
  return <section key={url + release} className="osp-page osp-stack osp-message-operation">
    <header className="osp-stack">
      <div className="osp-row osp-between">
        <div className="osp-row">
          <h2>Test a request</h2>
          <span className="osp-environment">Development only</span>
        </div>
        <a className="osp-link" href={entityPath(api) + '/definition'}>View definition</a>
      </div>
    </header>
    <TestTarget address="Base URL" value={url} facts={{ Service: service, Endpoint: endpoint, Release: release }} />
    {children(url)}
  </section>
}
