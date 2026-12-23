import { analysisReference } from './analysis'
import { choice, count, fields, name, records, timestamp } from './fields'
import type { Fields } from './fields'

export function observed(metadata: Fields, status: Fields) {
  const generation = count(metadata.generation)
  return generation === undefined || status.observedGeneration === generation ||
    status.observedGeneration === String(generation)
}

function pauseDescription(spec: Fields, status: Fields, step: Fields | undefined) {
  if (status.phase !== 'Paused') return undefined
  const reasons = records(status.pauseConditions).map(item => item.reason)
  if (reasons.includes('InconclusiveAnalysis')) return 'Analysis was inconclusive'
  if (spec.paused === true) return 'Paused manually'
  if (!step?.pause || typeof step.pause !== 'object' ||
      (reasons.length > 0 && !reasons.includes('CanaryPauseStep'))) return undefined
  const duration = fields(step.pause).duration
  if (duration === undefined) return 'Waiting for promotion'
  if (typeof duration === 'string' && /^\d{1,6}[smh]$/.test(duration)) return 'Timed pause · ' + duration
  if (count(duration) !== undefined) return 'Timed pause · ' + duration + 's'
  return 'Timed pause'
}

// The step index is zero-based. A pause retains the last setWeight.
// Do not infer a running step or a measured traffic share from the plan.
export function progressOf(metadata: Fields, spec: Fields, status: Fields) {
  if (!observed(metadata, status)) return undefined
  const steps = records(fields(fields(spec.strategy).canary).steps)
  const index = count(status.currentStepIndex)
  const aborted = status.abort === true
  const active = !aborted && index !== undefined && index < steps.length
  const stable = name(status.stableRS)
  const current = name(status.currentPodHash)
  const workload = status.workloadObservedGeneration
  // Aggregate counts can describe one revision only after a full convergence.
  const desired = count(spec.replicas)
  const stableReady = stable && current === stable && status.phase === 'Healthy' &&
    !aborted && count(metadata.generation) !== undefined && desired &&
    [status.replicas, status.updatedReplicas, status.availableReplicas, status.readyReplicas]
      .every(value => value === desired) ? desired : undefined
  let target: number | undefined
  if (active && current && stable && current !== stable) {
    for (const step of steps.slice(0, index + 1)) {
      if (step.setWeight !== undefined) {
        const weight = count(step.setWeight)
        target = weight !== undefined && weight <= 100 ? weight : undefined
      }
    }
  }
  return {
    phase: choice(status.phase, ['Healthy', 'Paused', 'Degraded', 'Progressing', 'Unknown']),
    step: active ? index + 1 : undefined,
    steps: steps.length,
    pause: aborted ? undefined : pauseDescription(spec, status, active ? steps[index] : undefined),
    target, stable, current, stableReady, aborted,
    abortedAt: aborted ? timestamp(status.abortedAt) : undefined,
    analysis: analysisReference(status),
    workloadGeneration: count(workload) !== undefined ? String(workload) : name(workload),
  }
}
