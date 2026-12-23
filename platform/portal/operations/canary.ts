import { one } from './fields'
import { parentOf, rolloutOf } from './resources'
import type { Resource } from './resources'
import type { Investigation } from './read'

function revisionOf(hash: string, rollout: Resource, nodes: Resource[]) {
  const set = one(nodes.filter(node => node.kind === 'ReplicaSet' &&
    node.hash === hash && parentOf(node, 'Rollout', nodes) === rollout))
  if (!set) {
    // A reduced tree may omit the Rollout's ReplicaSets. Never override
    // ambiguous ownership or evidence that a different revision is active.
    const ready = rollout.progress?.stableReady
    if (ready !== undefined && hash === rollout.progress?.stable &&
        !nodes.some(node => node.kind === 'ReplicaSet' && (node.hash === hash ||
          (parentOf(node, 'Rollout', nodes) === rollout && node.replicas !== 0)))) {
      return { hash, ready, fromRollout: true }
    }
    return { hash }
  }

  const pods = nodes.filter(node => node.kind === 'Pod' && parentOf(node, 'ReplicaSet', nodes) === set)
  const active = pods.filter(pod => !pod.terminating)
  const observedReady = active.filter(pod => pod.podReady === 'True').length
  const unready = active.filter(pod => pod.podReady === 'False').length
  const counted = active.length > 0 && active.every(pod => pod.podReady) &&
    (set.replicas === undefined || set.replicas === active.length)
  const conflict = pods.some(pod => pod.hash && pod.hash !== hash) ||
    (set.replicas !== undefined && active.length > set.replicas) ||
    (set.ready !== undefined && (observedReady > set.ready ||
      (set.replicas !== undefined && set.ready + unready > set.replicas)))
  if (conflict || set.terminating) return { hash }

  return {
    hash, replicas: set.replicas, pods: pods.length,
    ready: set.ready ?? (set.replicas === 0 ? 0 : counted ? observedReady : undefined),
  }
}

export type Revision = ReturnType<typeof revisionOf>

export function canaryOf(nodes: Resource[]) {
  const rollout = rolloutOf(nodes)
  const progress = rollout?.progress
  if (!rollout || !progress) return undefined
  const { stable, current } = progress
  return {
    rollout, progress,
    stable: stable ? revisionOf(stable, rollout, nodes) : undefined,
    candidate: current && stable && current !== stable ? revisionOf(current, rollout, nodes) : undefined,
  }
}

export type Canary = NonNullable<ReturnType<typeof canaryOf>>

export function recoveryOf({ progress, rollout, stable, candidate }: Canary, { binding, sources }: Investigation) {
  if (!progress.aborted) return undefined
  const target = rollout.desired
  const observedAt = sources.tree?.observedAt
  const restored = !!observedAt && (!progress.abortedAt || observedAt >= progress.abortedAt) &&
    target !== undefined && target > 0 &&
    stable?.ready === target && stable.replicas === target &&
    candidate?.replicas === 0 && candidate.pods === 0 &&
    (rollout.replicas === undefined || rollout.replicas === target) &&
    (rollout.ready === undefined || rollout.ready === target)
  const unchanged = !!(binding?.reconciled && binding.updated && progress.abortedAt &&
    binding.updated < progress.abortedAt && sources.binding?.observedAt &&
    sources.binding.observedAt >= progress.abortedAt)
  return { restored, unchanged }
}
