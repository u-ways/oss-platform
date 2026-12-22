import type { PortalContext, PortalHost, PortalProps, PortalResult, PortalSource } from '../contract'
import { requestsOf, windowEnd } from './analysis'
import { canaryOf } from './canary'
import { name, timestamp } from './fields'
import { analysisOf, bindingOf, componentOf, linkedAnalysis, treeOf, warningsOf } from './resources'
import type { Binding, Resource, Warning } from './resources'
import { workloadOf } from './relationships'

type Observation = {
  state: PortalResult['state'] | 'unverified'
  observedAt?: string
}

export type Investigation = {
  sources: Partial<Record<PortalSource, Observation>>
  component?: ReturnType<typeof componentOf>
  workload?: ReturnType<typeof workloadOf>
  pending?: PortalSource
  binding?: Binding
  resources: Resource[]
  warnings: Warning[]
  analysis?: ReturnType<typeof linkedAnalysis>
  traffic?: ReturnType<typeof requestsOf>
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
  onProgress?: (data: Investigation) => void,
): Promise<Investigation | undefined> {
  const result: Investigation = { sources: {}, resources: [], warnings: [] }
  if (signal.aborted) return undefined
  if (!validSelection(context) || !['diagnostics', 'canary', 'architecture'].includes(view)) return result
  const scope = { ...context }

  function pending(source: PortalSource) {
    if (!signal.aborted) onProgress?.({ ...result, sources: { ...result.sources }, pending: source })
  }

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
    const workload = binding && view === 'architecture'
      ? read('workload', data => workloadOf(data, scope)).then(value => {
          result.workload = value
          if (value && binding.release && !binding.pending && !result.sources.tree) pending('tree')
        })
      : undefined
    if (binding?.release && !binding.pending) {
      result.resources = await read('tree', data => treeOf(data, scope, binding)) ?? []
      if (view === 'architecture' && !result.sources.workload) pending('workload')
      if ((view === 'diagnostics' || view === 'architecture') && result.resources.length) {
        pending('events')
        result.warnings = await read('events', data => warningsOf(data, result.resources)) ?? []
      }
      if (view === 'canary' && scope.environment === 'production' && result.component.rolloutService) {
        const canary = canaryOf(result.resources)
        if (canary?.candidate) {
          const { rollout, candidate } = canary
          result.analysis = linkedAnalysis(rollout, result.resources, binding)
          if (!result.analysis) {
            pending('analysis')
            result.analysis = await read('analysis', data => analysisOf(data, rollout, binding))
          }
          const end = result.analysis && windowEnd(result.analysis)
          if (end) {
            pending('metrics')
            result.traffic = await read('metrics', data => requestsOf(data, rollout.namespace, candidate.hash, end))
          }
        }
      }
    }
    await workload
  }
  return signal.aborted ? undefined : result
}
