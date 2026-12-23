import type { PortalContext, PortalHost, PortalResult, PortalSource } from '../contract'

export type Fields = Record<string, unknown>

export function fields(value: unknown): Fields {
  return value && typeof value === 'object' && !Array.isArray(value) ? value as Fields : {}
}

export function items(value: unknown): unknown[] {
  return Array.isArray(value) ? value : []
}

export function name(value: unknown): string | undefined {
  return typeof value === 'string' && /^[a-z0-9][a-z0-9.-]{0,251}[a-z0-9]$|^[a-z0-9]$/.test(value)
    ? value : undefined
}

export function actor(value: unknown) {
  return typeof value === 'string' && /^[\w.-][\w. -]{0,79}(?:\[bot\])?$/.test(value) ? value : undefined
}

export function timestamp(value: unknown): string | undefined {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}T(?:[01]\d|2[0-3]):\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/.test(value)) return
  const time = Date.parse(value)
  const day = value.slice(0, 10)
  if (!Number.isFinite(time) || new Date(day).toISOString().slice(0, 10) !== day) return
  return new Date(time).toISOString()
}

export type Reading<T> = {
  state: PortalResult['state'] | 'mismatch'
  data?: T
  observedAt?: string
}

export type Reader = <T>(
  source: PortalSource,
  decode: (data: unknown) => T | undefined,
) => Promise<Reading<T>>

// One reader belongs to one host, selection and request lifetime. Keep raw replies
// and transport errors out of the view model, including after cancellation.
export function reader(host: PortalHost, context: PortalContext, signal: AbortSignal): Reader {
  return async (source, decode) => {
    if (signal.aborted) return { state: 'unavailable' }
    try {
      const result = await host.read(source, context, signal)
      if (signal.aborted) return { state: 'unavailable' }
      if (result.state !== 'ready' && result.state !== 'stale') return { state: result.state }
      const data = decode(result.data)
      if (data === undefined) return { state: 'mismatch' }
      return { state: result.state, data, observedAt: timestamp(result.observedAt) }
    } catch {
      return { state: 'unavailable' }
    }
  }
}

export function hasOwner(spec: Fields, context: PortalContext) {
  const owner = fields(spec.owner)
  return owner.projectName === context.project && owner.componentName === context.component
}

export function inScope(row: Fields, context: PortalContext) {
  return (row.namespace === undefined || row.namespace === context.namespace) &&
    (row.project === undefined || row.project === context.project) &&
    (row.component === undefined || row.component === context.component) &&
    (row.environment === undefined || row.environment === context.environment)
}

export function component(data: Fields, context: PortalContext) {
  const meta = fields(data.metadata)
  if (meta.name !== context.component || meta.namespace !== context.namespace ||
      fields(fields(data.spec).owner).projectName !== context.project) return
  const annotations = fields(meta.annotations)
  return {
    owner: annotations['backstage.io/owner'],
    repository: annotations['github.com/project-slug'],
    location: annotations['backstage.io/source-location'],
  }
}

export type Component = NonNullable<ReturnType<typeof component>>

export function catalogue(data: Fields, context: PortalContext): Component | undefined {
  const entity = fields(data.component)
  const meta = fields(entity.metadata)
  const annotations = fields(meta.annotations)
  const spec = fields(entity.spec)
  // The Backstage provider uses openchoreo.io annotations. A name alone
  // cannot select one of two same-named services in different projects.
  if (meta.name !== context.component || meta.namespace !== context.namespace ||
      (annotations['openchoreo.io/component'] ?? meta.name) !== context.component ||
      (annotations['openchoreo.io/namespace'] ?? meta.namespace) !== context.namespace ||
      (annotations['openchoreo.io/project'] ?? spec.system) !== context.project) return
  return {
    owner: spec.owner,
    repository: annotations['github.com/project-slug'],
    location: annotations['backstage.io/source-location'],
  }
}

export function groupOwner(primary: Component, catalogue?: Component) {
  const owner = primary.owner ?? catalogue?.owner
  if (typeof owner !== 'string' || !/^group:[a-z0-9][\w.-]{0,62}\/[a-z0-9][\w.-]{0,62}$/i.test(owner)) return
  if (typeof catalogue?.owner === 'string' && owner.toLowerCase() !== catalogue.owner.toLowerCase()) return
  return owner
}
