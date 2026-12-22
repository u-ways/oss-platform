import type { PortalContext, PortalHost, PortalProps, PortalResult, PortalSource } from '../contract'
import { name, timestamp } from './fields'
import { bindingOf, componentOf, treeOf, warningsOf } from './resources'
import type { Binding, Resource, Warning } from './resources'

type Observation = {
  state: PortalResult['state'] | 'unverified'
  observedAt?: string
}

export type Investigation = {
  sources: Partial<Record<PortalSource, Observation>>
  component?: ReturnType<typeof componentOf>
  binding?: Binding
  resources: Resource[]
  warnings: Warning[]
}

export function validSelection(scope: PortalContext) {
  return [scope.namespace, scope.project, scope.component].every(value =>
    name(value) && !value.includes('.')) &&
    ['development', 'staging', 'production'].includes(scope.environment)
}

// A transport may ignore abort. Settle independently and never publish its late reply.
async function boundedRead(host: PortalHost, source: PortalSource, scope: PortalContext,
                           signal: AbortSignal, timeout: number): Promise<PortalResult> {
  const controller = new AbortController()
  const cancel = () => controller.abort()
  const stopped = new Promise<PortalResult>(resolve => {
    controller.signal.addEventListener('abort', () => resolve({ state: 'unavailable' }), { once: true })
  })
  const timer = setTimeout(cancel, timeout)
  signal.addEventListener('abort', cancel, { once: true })
  try {
    return await Promise.race([host.read(source, scope, controller.signal), stopped])
  } catch {
    // Transport exceptions can contain raw request URLs and API responses.
    return { state: 'unavailable' }
  } finally {
    signal.removeEventListener('abort', cancel)
    clearTimeout(timer)
  }
}

export async function investigate(
  { context, view, host }: PortalProps, signal: AbortSignal, timeout = 8000,
): Promise<Investigation | undefined> {
  const result: Investigation = { sources: {}, resources: [], warnings: [] }
  if (signal.aborted) return undefined
  if (!validSelection(context) || !['diagnostics', 'canary', 'architecture'].includes(view)) return result
  const scope = { ...context }

  async function read<T>(source: PortalSource, project: (data: unknown) => T | undefined) {
    if (signal.aborted) return undefined
    const response = await boundedRead(host, source, scope, signal, timeout)
    if (signal.aborted) return undefined
    const observedAt = 'observedAt' in response ? timestamp(response.observedAt) : undefined
    const observation: Observation = { state: response.state, observedAt }
    result.sources[source] = observation
    if (response.state !== 'ready') return undefined
    const value = observedAt ? project(response.data) : undefined
    if (value === undefined) observation.state = 'unverified'
    return value
  }

  // Never select the first item in a list, fall back to another environment
  // or infer permission from the catalogue owner.
  result.component = await read('component', data => componentOf(data, scope))
  if (result.component) {
    const binding = await read('binding', data => bindingOf(data, scope))
    result.binding = binding
    if (binding?.release) {
      result.resources = await read('tree', data => treeOf(data, scope, binding)) ?? []
      if (view === 'diagnostics' && result.resources.length) {
        result.warnings = await read('events', data => warningsOf(data, result.resources)) ?? []
      }
    }
  }
  return signal.aborted ? undefined : result
}
