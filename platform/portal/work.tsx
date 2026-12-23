import { useEffect, useMemo, useState, type ComponentType, type ReactNode } from 'react'
import { failure, type Reading } from './access'
import { permitted, releaseAccess, requireAccess, type ReleaseAccess } from './bindings'
import { entries, environments, providedBy, receiptGraph, visibleService, type Entry } from './catalogue'
import type { PortalContext, PortalView } from './contract'
import { createHost, readComponent } from './host'
import { firstEnvironment, useServices } from './inspection'
import { Favourite } from './personal'
import { Receipts } from './receipts'
import { entityPath, parseWork, scopeOf, viewList, viewNames, workPath, type NativeLinks } from './routes'
import { Status, type PageData } from './session'

export type Permissions = ComponentType<{
  service: Entry
  scope: PortalContext
  children(links: NativeLinks): ReactNode
}>

type WorkProps = PageData & { search: string, navigate(to: string): void, Permissions: Permissions }

export function Work(props: WorkProps) {
  const { search, directory, retry } = props
  const selection = useMemo(() => parseWork(search), [search])
  const service = selection && visibleService(directory, selection.context)
  const missing = service ? directory.environment : directory.component
  if (!selection || !service || !environments(directory, service).includes(selection.context.environment)) {
    return <section className="osp-page osp-stack">
      <h1>Find a service</h1>
      {selection && !['ready', 'empty'].includes(missing.state)
        ? <Status name="this selection" retry={retry} result={missing} />
        : <p>Choose a service and environment you can access.</p>}
      <a href="/catalog">Browse the catalogue</a>
    </section>
  }
  return <VerifiedWork key={search} {...props} service={service} {...selection} />
}

function VerifiedWork(props: WorkProps & { service: Entry, view: PortalView, context: PortalContext }) {
  const { service, context, Permissions, retry } = props
  const access = useServiceAccess(props, service, context)
  if (access.state !== 'ready') return <div className="osp-page osp-stack">
    <Status result={access} name="this service" retry={retry} />
    <a href="/catalog">Browse the catalogue</a>
  </div>
  return <Permissions scope={context} service={service}>
    {links => <SelectedWork {...props} access={access.data} links={links} />}
  </Permissions>
}

function useServiceAccess({ read, directory }: PageData, service: Entry, context: PortalContext) {
  const [access, setAccess] = useState<Reading<ReleaseAccess>>({ state: 'loading' })
  const { environment } = directory
  useEffect(() => {
    const controller = new AbortController()
    readComponent(read, context, controller.signal).then(async () => {
      const data = await releaseAccess(read, directory, service, controller.signal)
      requireAccess(data, context.environment)
      if (!controller.signal.aborted) setAccess({ state: 'ready', data, observedAt: new Date().toISOString() })
    }).catch(error => {
      if (!controller.signal.aborted) setAccess(failure(error))
    })
    return () => controller.abort()
  }, [read, context, service, environment])
  return access
}

function SelectedWork(props: WorkProps & {
  service: Entry, view: PortalView, context: PortalContext, links: NativeLinks, access: ReleaseAccess
}) {
  const { service, context, view, registry, directory, navigate, read, links, access, preferences, retry } = props
  const { logs, events, metrics } = links
  const host = useMemo(() => createHost(read, directory, registry, context, access, { logs, events, metrics }, retry),
    [read, directory, registry, context, access, logs, events, metrics, retry])
  const owner = host.href('owner', context)
  const View = registry[view]
  const message = View && receiptGraph(directory, service)
  const { visit } = preferences
  useEffect(() => { visit(context) }, [visit, context])
  return <section className="osp-page osp-stack">
    <div className="osp-row">
      <a href="/">Home</a>
      {owner && <a href={owner}>{entries(directory.group).find(team => team.ref === service.owner)?.title}</a>}
      <a href={entityPath(service)}>Catalogue entry</a>
    </div>
    <header className="osp-row osp-between">
      <div>
        <p className="osp-muted">{context.namespace} / {context.project}</p>
        <div className="osp-row">
          <h1>{context.component}</h1>
          <Favourite service={service} preferences={preferences} />
        </div>
      </div>
      <label>Environment
        <select value={context.environment} onChange={event =>
          navigate(workPath(view, scopeOf(service, event.currentTarget.value)))}>
          {permitted(access).map(env => <option key={env}>{env}</option>)}
        </select>
      </label>
    </header>
    <nav className="osp-row osp-tabs" aria-label="Service views">
      {viewList.map(item => registry[item] &&
        <a key={item} href={host.href(item, context)} aria-current={view === item ? 'page' : undefined}>{viewNames[item]}</a>)}
    </nav>
    {message && (view === 'service' || view === 'architecture') &&
      <Receipts {...props} selected={service} mode={view === 'service' ? 'summary' : 'architecture'} />}
    {!View ? <p>This view is unavailable. <a href={entityPath(service)}>Open the service in the catalogue</a>.</p>
      : message && view === 'api' ? <Receipts {...props} selected={service} mode="message" />
      : <View context={context} view={view} host={host} />}
  </section>
}

// This card appears on an existing entity, without replacing native tabs or links.
export function Shortcuts(props: PageData & { entity: Entry }) {
  const { entity, directory } = props
  const matches = entries(directory.component).filter(item =>
    entity.kind === 'api' ? providedBy(entity, item) : item.ref === entity.ref)
  const [service] = matches
  if (matches.length !== 1 || !environments(directory, service).length) return null
  return <VerifiedLinks {...props} service={service} />
}

function VerifiedLinks(props: PageData & { entity: Entry, service: Entry }) {
  const { entity, service, registry } = props
  const [confirmed] = useServices(props, [service], 'recent').services
  const environment = confirmed && firstEnvironment(confirmed, props.preferences.saved)
  if (!environment) return null
  const scope = scopeOf(service, environment)
  const view = entity.kind === 'api' ? 'api' : 'service'
  return <>
    {entity.kind === 'component' && receiptGraph(props.directory, service) &&
      <Receipts {...props} selected={service} mode="summary" />}
    <nav className="osp-row osp-card" aria-label="Service shortcuts">
      {registry[view] && <a href={workPath(view, scope)}>{entity.kind === 'api' ? 'API examples' : 'Service overview'}</a>}
      {registry.diagnostics && <a href={workPath('diagnostics', scope)}>Diagnostics</a>}
      <span className="osp-muted">{environment}</span>
    </nav>
  </>
}
