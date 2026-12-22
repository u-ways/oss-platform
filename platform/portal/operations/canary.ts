import { one } from './fields'
import { parentOf, rolloutOf } from './resources'
import type { Resource } from './resources'

function revisionOf(hash: string, rollout: Resource, nodes: Resource[]) {
  const set = one(nodes.filter(node => node.kind === 'ReplicaSet' &&
    node.hash === hash && parentOf(node, 'Rollout', nodes) === rollout))
  if (!set) return { hash }

  const pods = nodes.filter(node => node.kind === 'Pod' && parentOf(node, 'ReplicaSet', nodes) === set)
  const active = pods.filter(pod => !pod.terminating)
  const observedReady = active.filter(pod => pod.podReady === 'True').length
  const counted = active.length > 0 && active.every(pod => pod.podReady)
  const conflict = pods.some(pod => pod.hash && pod.hash !== hash) ||
    (set.replicas !== undefined && active.length > set.replicas) ||
    (set.ready !== undefined && (observedReady > set.ready ||
      (set.replicas !== undefined && set.ready > set.replicas) ||
      (counted && set.replicas === active.length && observedReady !== set.ready)))
  if (conflict || set.terminating) return { hash }

  return {
    hash, replicas: set.replicas, pods: pods.length,
    ready: set.ready ?? (counted ? observedReady : undefined),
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
    candidate: current && current !== stable ? revisionOf(current, rollout, nodes) : undefined,
  }
}
