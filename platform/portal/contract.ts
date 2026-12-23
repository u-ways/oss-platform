export type PortalContext = {
  namespace: string
  project: string
  component: string
  environment: string
}
export type PortalView = 'service' | 'compare' | 'api' | 'history'
  | 'diagnostics' | 'canary' | 'architecture'
export type PortalSource = 'catalogue' | 'component' | 'workload' | 'binding'
  | 'release' | 'route' | 'builds' | 'history' | 'tree' | 'events'
  | 'rollout' | 'analysis' | 'metrics' | 'requests'
export type PortalResult =
  | { state: 'ready' | 'stale', data: unknown, observedAt: string }
  | { state: 'empty' | 'denied' | 'unavailable' }
export type PortalHost = {
  read(source: PortalSource, scope: PortalContext, signal: AbortSignal): Promise<PortalResult>
  href(view: PortalView | 'owner' | 'definition' | 'logs' | 'events' | 'metrics',
       scope: PortalContext): string | undefined
}
export type PortalProps = { context: PortalContext, view: PortalView, host: PortalHost }
