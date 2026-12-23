import type { PortalContext, PortalHost, PortalProps, PortalResult, PortalSource } from '../contract'
import { requestsOf, windowEnd } from './analysis'
import { canaryOf } from './canary'
import { name, timestamp } from './fields'
import {
  analysisOf, bindingOf, completeRollout, componentOf, eventsOf, linkedAnalysis, matchingRuns,
  partialRollout, treeOf,
} from './resources'
import type { Binding, Resource, Warning } from './resources'
import { workloadOf } from './relationships'
import { serviceUsage } from './usage'

type Observation = {
  state: PortalResult['state'] | 'unverified'
  observedAt?: string
}

export type Investigation = {
  sources: Partial<Record<PortalSource, Observation>>
  component?: ReturnType<typeof componentOf>
  workload?: ReturnType<typeof workloadOf>
  pending?: PortalSource[]
  eventCoverage?: Set<string>
  binding?: Binding
  resources: Resource[]
  warnings: Warning[]
  analysis?: ReturnType<typeof linkedAnalysis>
  ambiguousAnalysis?: boolean
  traffic?: ReturnType<typeof requestsOf>
  usage?: ReturnType<typeof serviceUsage>
}

export function validSelection(scope: PortalContext) {
  // The signed-in host resolves visibility, including which environments exist.
  return [scope.namespace, scope.project, scope.component, scope.environment].every(value =>
    name(value) && !value.includes('.'))
}

// The host keys a binding and its resource tree by signal. Reuse it for
// sequential reads in this investigation only. A transport may ignore abort,
// so settle on cancellation even if its response never arrives.
function boundedReader(host: PortalHost, scope: PortalContext, signal: AbortSignal, timeout: number) {
  const controller = new AbortController()
  const cancel = () => controller.abort()
  const stopped = new Promise<PortalResult>(resolve => {
    controller.signal.addEventListener('abort', () => resolve({ state: 'unavailable' }), { once: true })
  })
  return async (source: PortalSource): Promise<PortalResult> => {
    if (signal.aborted || controller.signal.aborted) return { state: 'unavailable' }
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
}

export async function investigate(
  { context, view, host }: PortalProps, signal: AbortSignal, timeout = 8000,
  onProgress?: (data: Investigation) => void,
): Promise<Investigation | undefined> {
  const result: Investigation = { sources: {}, resources: [], warnings: [] }
  if (signal.aborted) return undefined
  if (!validSelection(context) || !['diagnostics', 'canary', 'architecture'].includes(view)) return result
  const scope = { ...context }

  const readSnapshot = boundedReader(host, scope, signal, timeout)
  const waiting = new Set<PortalSource>()
  function publish() {
    if (waiting.size && !signal.aborted) {
      onProgress?.({ ...result, sources: { ...result.sources }, pending: [...waiting] })
    }
  }

  async function read<T>(source: PortalSource, project: (data: unknown, observedAt: string) => T | undefined) {
    if (signal.aborted) return undefined
    waiting.add(source)
    if (source === 'tree' || result.sources.tree) publish()
    if (signal.aborted) return undefined
    // Independent sources must not cancel the resource investigation on timeout.
    const load = source === 'workload' || source === 'metrics'
      ? boundedReader(host, scope, signal, timeout) : readSnapshot
    const response = await load(source)
    waiting.delete(source)
    if (signal.aborted) return undefined
    const observedAt = 'observedAt' in response ? timestamp(response.observedAt) : undefined
    const observation: Observation = { state: response.state, observedAt }
    result.sources[source] = observation
    if (response.state !== 'ready') return undefined
    const value = observedAt ? project(response.data, observedAt) : undefined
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
          publish()
        })
      : undefined
    const usage = binding?.release && !binding.pending && view === 'diagnostics'
      ? read('metrics', serviceUsage).then(value => {
          result.usage = value
          publish()
        })
      : undefined
    if (binding?.release && !binding.pending) {
      result.resources = await read('tree', data => treeOf(data, scope, binding)) ?? []
      const production = scope.environment === 'production' && result.component.rolloutService
      const partial = production && partialRollout(result.resources)
      if (partial) {
        const full = await read('rollout', data => completeRollout(data, scope, binding, partial))
        if (full) result.resources = result.resources.map(item => item === partial ? full : item)
      }
      if ((view === 'diagnostics' || view === 'architecture') && result.resources.length) {
        const events = await read('events', data => eventsOf(data, result.resources, binding))
        result.warnings = events?.warnings ?? []
        result.eventCoverage = events?.covered
      }
      if (view === 'canary' && production) {
        const canary = canaryOf(result.resources)
        if (canary?.candidate) {
          const { rollout, candidate } = canary
          const runs = matchingRuns(rollout, result.resources, binding)
          if (runs.length > 1) {
            result.ambiguousAnalysis = true
          } else {
            result.analysis = linkedAnalysis(rollout, runs[0], binding) ??
              await read('analysis', data => analysisOf(data, scope, rollout, binding, result.resources))
          }
          const end = result.analysis && windowEnd(result.analysis)
          if (end) {
            result.traffic = await read('requests', data => requestsOf(data, rollout.namespace, candidate.hash, end))
          }
        }
      }
    }
    publish()
    await Promise.all([workload, usage])
  }
  return signal.aborted ? undefined : result
}
