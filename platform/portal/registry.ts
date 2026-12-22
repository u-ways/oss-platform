import type { ComponentType } from 'react'
import type { PortalContext, PortalProps, PortalView } from './contract'

type Feature = ComponentType<PortalProps>
export type Registry = Partial<Record<PortalView, Feature>>

// Each bundle imports just the entry points that were present at build time.
export function register(services?: Feature, operations?: Feature): Registry {
  return {
    ...(services && { service: services, compare: services, api: services, history: services }),
    ...(operations && { diagnostics: operations, canary: operations, architecture: operations }),
  }
}

export function sameScope(a: PortalContext, b: PortalContext): boolean {
  return a.namespace === b.namespace && a.project === b.project &&
    a.component === b.component && a.environment === b.environment
}
