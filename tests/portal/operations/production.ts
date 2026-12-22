import { deploy, node, ref, tree } from './fixtures'

export const rollout = ref('Rollout', deploy.name)
export const stable = 'db5676dc8'
export const candidate = 'c684db8f9'

export function labels(hash: string) {
  return { labels: { 'rollouts-pod-template-hash': hash } }
}

export function rolloutNode(change: Record<string, unknown> = {}) {
  return node('Rollout', rollout.name, {
    metadata: { generation: 4 },
    spec: {
      replicas: 4,
      workloadRef: { apiVersion: 'apps/v1', kind: 'Deployment', name: deploy.name, scaleDown: 'never' },
      strategy: { canary: { steps: [
        { setWeight: 25 }, { pause: {} }, { setWeight: 50 },
        { pause: { duration: '30s' } }, { setWeight: 75 }, { pause: { duration: '30s' } },
      ] } },
    },
    status: {
      phase: 'Paused', observedGeneration: '4', workloadObservedGeneration: '3',
      stableRS: stable, currentPodHash: candidate, currentStepIndex: 1,
      pauseConditions: [{ reason: 'CanaryPauseStep' }], replicas: 4, readyReplicas: 4,
      ...change,
    },
  })
}

export const parked = node('Deployment', deploy.name, {
  metadata: { generation: 3 }, spec: { replicas: 0 }, status: { observedGeneration: 3 },
})

export function replicaSet(hash: string, replicas?: number, readyReplicas?: number, parent = rollout) {
  return node('ReplicaSet', 'api-' + hash, {
    metadata: labels(hash), status: { replicas, readyReplicas },
  }, [parent])
}

export function replica(hash: string, index: number, ready: boolean) {
  return node('Pod', 'api-' + hash + '-' + index, {
    metadata: labels(hash), status: { conditions: [{ type: 'Ready', status: ready ? 'True' : 'False' }] },
  }, [ref('ReplicaSet', 'api-' + hash)])
}

export function pausedTree() {
  return tree([
    parked, rolloutNode(), replicaSet(stable, 3, 3), replicaSet(candidate, 1, 1),
    replica(stable, 1, true), replica(stable, 2, true), replica(stable, 3, true), replica(candidate, 1, true),
  ])
}

export const analysisName = 'api-analysis'
export const windowStart = '2026-12-10T13:09:00Z'
export const windowEnd = '2026-12-10T13:10:00Z'

export function analysisRun(phase = 'Successful', value = '[1]', hash = candidate) {
  return {
    kind: 'AnalysisRun',
    metadata: {
      ...ref('AnalysisRun', analysisName), ...labels(hash), ownerReferences: [rollout],
      creationTimestamp: '2026-12-10T13:05:00Z',
    },
    status: {
      phase: 'Running',
      metricResults: [
        { name: 'canary-scraped', phase: 'Running', measurements: [
          { phase: 'Successful', startedAt: windowEnd, finishedAt: windowEnd, value: '[1]' },
        ] },
        { name: 'success-rate', phase: 'Running', measurements: [
          { phase, startedAt: windowEnd, finishedAt: windowEnd, value },
        ] },
      ],
    },
  }
}

export const aborted = {
  phase: 'Degraded', abort: true, abortedAt: '2026-12-10T13:10:30Z',
  currentStepIndex: null, pauseConditions: [],
}

export function abortTree(remaining = false) {
  return tree([
    parked, rolloutNode(aborted), replicaSet(stable, 4, 4), replicaSet(candidate, remaining ? 1 : 0, 0),
    ...(remaining ? [replica(candidate, 1, false)] : []),
  ])
}
