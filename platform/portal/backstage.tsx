// The only file that depends on Backstage. It is type-checked inside the pinned workspace.
import { useCallback, useMemo, type ReactNode } from 'react'
import { useLocation, useNavigate } from 'react-router-dom'
import { discoveryApiRef, errorApiRef, fetchApiRef, identityApiRef, useApi, type ApiRef } from '@backstage/core-plugin-api'
import { ApiBlueprint, AppRootElementBlueprint, createFrontendModule, createFrontendPlugin,
  createRouteRef, PageBlueprint } from '@backstage/frontend-plugin-api'
import GroupIcon from '@material-ui/icons/People'
import { HomePageLayoutBlueprint } from '@backstage/plugin-home-react/alpha'
import { starredEntitiesApiRef, useEntity, type StarredEntitiesApi } from '@backstage/plugin-catalog-react'
import { EntityCardBlueprint, EntityContentLayoutBlueprint } from '@backstage/plugin-catalog-react/alpha'
import { ApiTryOut, openChoreoAuthApiRef } from '@openchoreo/backstage-plugin'
import { observabilityApiRef } from '@openchoreo/backstage-plugin-openchoreo-observability'
import { openchoreoEventsViewPermission, openchoreoLogsViewPermission, openchoreoMetricsViewPermission } from '@openchoreo/backstage-plugin-common'
import { useAuthEnabled, useAuthzEnabled, useEnvScopedPermission, useObservabilityEnabled } from '@openchoreo/backstage-plugin-react'
import { registry } from './available'
import { bounded, connect, type Connection } from './access'
import { entry, isReceiptApi, managedGroup } from './catalogue'
import { DevelopmentConsole } from './DevelopmentConsole'
import { HttpApi } from './HttpApi'
import { Home } from './home'
import { changeStar, stars, starUpdates } from './personal'
import { Receipts } from './receipts'
import { Session, type PageData } from './session'
import { Setup } from './setup'
import { GroupOverview, Teams } from './teams'
import { Shortcuts, Work, type Permissions } from './work'
import './portal.css'

const dependencies = { auth: openChoreoAuthApiRef, identity: identityApiRef, discovery: discoveryApiRef, fetchApi: fetchApiRef }
type Client = { [K in keyof typeof dependencies]: typeof dependencies[K] extends ApiRef<infer T> ? T : never }

function caller({ auth, identity, discovery, fetchApi }: Client, enabled = true): Connection {
  return {
    origin: window.location.origin,
    async identity() {
      if (!enabled || !await auth.getAccessToken(undefined, { optional: true })) return ''
      const current = await auth.getBackstageIdentity({ optional: true })
      const signedInRef = (await identity.getBackstageIdentity()).userEntityRef
      return current?.identity.userEntityRef === signedInRef ? signedInRef : ''
    },
    discover: (plugin: string) => discovery.getBaseUrl(plugin),
    fetch: (url: string, options: RequestInit) => fetchApi.fetch(url, options),
  }
}

function Portal({ children }: { children(data: PageData): ReactNode }) {
  const identity = useApi(identityApiRef)
  const auth = useApi(openChoreoAuthApiRef)
  const discovery = useApi(discoveryApiRef)
  const fetchApi = useApi(fetchApiRef)
  const observer = useApi(observabilityApiRef)
  const signedIn = useAuthEnabled()
  const authorised = useAuthzEnabled()
  const navigate = useNavigate()
  const { pathname, search } = useLocation()
  const connection = useMemo<Connection>(() => ({
    ...caller({ auth, identity, discovery, fetchApi }, signedIn && authorised),
    metrics: (scope, startTime, endTime) => observer.getMetrics(
      scope.environment, scope.component, scope.namespace, scope.project,
      { startTime, endTime, step: '15s', type: 'resource' }),
  }), [identity, auth, discovery, fetchApi, signedIn, authorised, observer])
  const subscribe = useCallback((invalidate: () => void) => {
    const subscription = auth.sessionState$().subscribe({ next: invalidate })
    return () => subscription.unsubscribe()
  }, [auth])
  return <Session connection={connection} location={pathname + search} registry={registry}
    navigate={navigate} subscribe={subscribe}>{children}</Session>
}

const NativePermissions: Permissions = ({ service, scope, children }) => {
  const enabled = useObservabilityEnabled()
  const selection = { resourceRef: service.ref, environment: scope.environment }
  const logs = useEnvScopedPermission({ ...selection, permission: openchoreoLogsViewPermission })
  const metrics = useEnvScopedPermission({ ...selection, permission: openchoreoMetricsViewPermission })
  const events = useEnvScopedPermission({ ...selection, permission: openchoreoEventsViewPermission })
  return <>{children({
    logs: enabled && logs.allowed && !logs.loading,
    metrics: enabled && metrics.allowed && !metrics.loading,
    events: enabled && events.allowed && !events.loading,
  })}</>
}

function ServicePage() {
  const navigate = useNavigate()
  const { search } = useLocation()
  return <Portal>{data => <Work {...data} search={search} navigate={navigate} Permissions={NativePermissions} />}</Portal>
}

// Recheck the signed-in catalogue on every tab, including a direct link to Try Out.
export function ApiPage({ source }: { source?: boolean }) {
  const { entity } = useEntity()
  if (!isReceiptApi(entity)) return <Portal>{data =>
    <HttpApi {...data} entity={entity} definition={!!source} />}
  </Portal>
  return <Portal>{data => <Receipts {...data} mode={source ? 'definition' : 'message'} />}</Portal>
}

export function EntityTryOut() {
  const { entity } = useEntity()
  if (!isReceiptApi(entity)) return <Portal>{data =>
    <DevelopmentConsole {...data} entity={entity}>{url => <ApiTryOut developmentUrl={url} />}</DevelopmentConsole>}
  </Portal>
  return <Portal>{data => <Receipts {...data} mode="try-out" />}</Portal>
}

function EntityLinks() {
  const { entity } = useEntity()
  const item = entry(entity, entity.kind.toLowerCase() === 'api' ? 'api' : 'component')
  if (!item) return null
  return <Portal>{data => <Shortcuts {...data} entity={item} />}</Portal>
}

const service = PageBlueprint.make({
  name: 'service', params: { path: '/work', noHeader: true, loader: async () => <ServicePage /> },
})

const shortcuts = EntityCardBlueprint.make({
  name: 'service-shortcuts',
  params: {
    filter: entity => Boolean(entry(entity, 'component') || entry(entity, 'api')),
    loader: async () => <EntityLinks />,
  },
})

function TeamPage() {
  const { entity } = useEntity()
  const team = entry(entity, 'group')
  if (!team) return <a href="/teams">Find a team</a>
  return <Portal>{data => <GroupOverview {...data} teamRef={team.ref} />}</Portal>
}

const teamsRoute = createRouteRef()
const teams = PageBlueprint.make({
  name: 'teams',
  params: {
    path: '/teams', title: 'Teams', routeRef: teamsRoute, icon: <GroupIcon />, noHeader: true,
    loader: async () => <Portal>{data => <Teams {...data} />}</Portal>,
  },
})

const teamOverview = EntityContentLayoutBlueprint.make({
  name: 'team-overview',
  params: { filter: entity => managedGroup(entity), loader: async () => TeamPage },
})

function StartService() {
  const { search } = useLocation()
  return <Portal>{data => <Setup {...data} search={search} />}</Portal>
}

const setup = PageBlueprint.make({
  name: 'setup', params: { path: '/start-service', noHeader: true, loader: async () => <StartService /> },
})

const discovery = createFrontendPlugin({
  pluginId: 'osp', routes: { teams: teamsRoute },
  extensions: [teams, teamOverview, setup, service, ...(Object.keys(registry).length ? [shortcuts] : [])],
})

function DeveloperHome() {
  return <Portal>{data => <Home {...data} />}</Portal>
}

const home = createFrontendModule({
  pluginId: 'home',
  extensions: [HomePageLayoutBlueprint.make({ params: { loader: async () => DeveloperHome } })],
})

// The original page visit listener records titles and paths but loses environment
// selection. Use one small, clearable collection of scoped references instead.
const visits = createFrontendModule({
  pluginId: 'openchoreo-portal-app',
  extensions: [AppRootElementBlueprint.make({ name: 'visit-listener', disabled: true, params: { element: <></> } })],
})

// Native catalogue and template controls consume StarredEntitiesApi. An update
// carries no refs. Subscribers always read them under the current identity.
function nativeStars(client: Client, failed: () => void): StarredEntitiesApi {
  const connection = caller(client)
  const listeners = new Set<(data: Set<string>) => void>()
  let active: AbortController | undefined
  let session = new AbortController()
  function publish(data: Set<string>) {
    for (const listener of listeners) listener(new Set(data))
  }
  function refresh() {
    if (!listeners.size || active) return
    const controller = new AbortController()
    active = controller
    const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(12000)])
    bounded(connection.identity(), signal).then(account =>
      stars(connect(connection, account, () => publish(new Set())), signal)
    ).then(data => {
      if (!signal.aborted) publish(data)
    }).catch(() => {
      if (!controller.signal.aborted) publish(new Set())
    }).finally(() => { if (active === controller) active = undefined })
  }
  function invalidate() {
    active?.abort()
    active = undefined
    refresh()
  }
  starUpdates.addEventListener('change', invalidate)
  client.auth.sessionState$().subscribe({ next() {
    session.abort()
    session = new AbortController()
    publish(new Set())
    invalidate()
  } })
  const observable: ReturnType<StarredEntitiesApi['starredEntitie$']> = {
    [Symbol.observable]() { return this },
    subscribe(observer) {
      const next = (refs: Set<string>) => typeof observer === 'function' ? observer(refs) : observer?.next?.(refs)
      listeners.add(next)
      refresh()
      return {
        get closed() { return !listeners.has(next) },
        unsubscribe() { listeners.delete(next) },
      }
    },
  }
  return {
    starredEntitie$: () => observable,
    async toggleStarred(ref) {
      const { signal } = session
      try {
        const deadline = AbortSignal.any([signal, AbortSignal.timeout(12000)])
        const account = await bounded(connection.identity(), deadline)
        await changeStar(connection, account, connect(connection, account, invalidate), deadline, ref)
      } catch {
        if (!signal.aborted) failed()
      }
    },
  }
}

const favourites = createFrontendModule({
  pluginId: 'catalog',
  extensions: [ApiBlueprint.make({
    name: 'starred-entities',
    params: define => define({
      api: starredEntitiesApiRef, deps: { ...dependencies, errors: errorApiRef },
      factory: client => nativeStars(client, () => client.errors.post(new Error('Could not save favourites.'))),
    }),
  })],
})

export const portalFeatures = [discovery, home, visits, favourites]
