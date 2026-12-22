// The only file that depends on Backstage. It is type-checked inside the pinned workspace.
import { useCallback, useMemo, type ReactNode } from 'react'
import { useLocation, useNavigate } from 'react-router-dom'
import { discoveryApiRef, fetchApiRef, identityApiRef, useApi } from '@backstage/core-plugin-api'
import { AppRootElementBlueprint, createFrontendModule, createFrontendPlugin, createRouteRef, PageBlueprint } from '@backstage/frontend-plugin-api'
import GroupIcon from '@material-ui/icons/People'
import { HomePageLayoutBlueprint } from '@backstage/plugin-home-react/alpha'
import { useEntity } from '@backstage/plugin-catalog-react'
import { EntityCardBlueprint, EntityContentLayoutBlueprint } from '@backstage/plugin-catalog-react/alpha'
import { openChoreoAuthApiRef } from '@openchoreo/backstage-plugin'
import { openchoreoEventsViewPermission, openchoreoLogsViewPermission, openchoreoMetricsViewPermission } from '@openchoreo/backstage-plugin-common'
import { useAuthEnabled, useAuthzEnabled, useEnvScopedPermission, useObservabilityEnabled } from '@openchoreo/backstage-plugin-react'
import { registry } from './available'
import { entry, managedGroup } from './catalogue'
import { Home } from './home'
import { Session, type PageData } from './session'
import { Setup } from './setup'
import { GroupOverview, Teams } from './teams'
import { Shortcuts, Work, type Permissions } from './work'
import './portal.css'

function Portal({ children }: { children(data: PageData): ReactNode }) {
  const identity = useApi(identityApiRef)
  const auth = useApi(openChoreoAuthApiRef)
  const discovery = useApi(discoveryApiRef)
  const fetchApi = useApi(fetchApiRef)
  const signedIn = useAuthEnabled()
  const authorised = useAuthzEnabled()
  const navigate = useNavigate()
  const { pathname, search } = useLocation()
  const connection = useMemo(() => ({
    origin: window.location.origin,
    async identity() {
      if (!signedIn || !authorised || !await auth.getAccessToken(undefined, { optional: true })) return ''
      const current = await auth.getBackstageIdentity({ optional: true })
      const signedInRef = (await identity.getBackstageIdentity()).userEntityRef
      return current?.identity.userEntityRef === signedInRef ? signedInRef : ''
    },
    discover: (plugin: string) => discovery.getBaseUrl(plugin),
    fetch: (url: string, options: RequestInit) => fetchApi.fetch(url, options),
  }), [identity, auth, discovery, fetchApi, signedIn, authorised])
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

export const portalFeatures = [discovery, home, visits]
