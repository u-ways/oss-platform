import assert from 'node:assert/strict'
import { test } from 'node:test'
import { canaryOf } from '../../../platform/portal/operations/canary'
import { investigate } from '../../../platform/portal/operations/read'
import { deploymentOf } from '../../../platform/portal/operations/resources'
import { development, developmentTree, node, reader, ready, responses, scope, tree } from './fixtures'
import { candidate, parked, pausedTree, replica, replicaSet, rollout, rolloutNode, stable } from './production'

async function status(value: unknown, context = scope) {
  const { host, calls } = reader(responses({ tree: ready(value) }, context.environment))
  const data = await investigate({ context, host, view: 'canary' }, new AbortController().signal)
  assert.ok(data)
  assert.ok(calls.every(call => call.scope.environment === context.environment))
  return { canary: canaryOf(data.resources), deployment: deploymentOf(data.resources) }
}

test('production follows the parked Deployment reference and counts stable and candidate separately', async () => {
  const { canary, deployment } = await status(pausedTree())
  assert.equal(deployment?.desired, 0)
  assert.equal(canary?.rollout.desired, 4)
  assert.equal(canary.progress.pause, 'Waiting for promotion')
  assert.equal(canary.progress.target, 25)
  assert.equal(canary.stable?.hash, stable)
  assert.equal(canary.stable.ready, 3)
  assert.equal(canary.candidate?.hash, candidate)
  assert.equal(canary.candidate.ready, 1)
})

test('a converged Rollout identifies the single ready revision when the tree omits its ReplicaSet', async () => {
  const healthy = {
    phase: 'Healthy', currentPodHash: stable, updatedReplicas: 4, availableReplicas: 4,
    currentStepIndex: 6, pauseConditions: [],
  }
  const current = rolloutNode(healthy)
  const { canary } = await status(tree([parked, current]))
  assert.equal(canary?.stable?.ready, 4)
  assert.equal(canary?.stable?.fromRollout, true)
  assert.equal(canary?.candidate, undefined)
  for (const change of [
    { observedGeneration: '3' }, { abort: true }, { phase: 'Progressing' }, { currentPodHash: candidate },
    { updatedReplicas: undefined }, { updatedReplicas: 3 }, { availableReplicas: 3 }, { replicas: 5 },
    { readyReplicas: 3 }, { stableRS: undefined },
  ]) {
    const result = await status(tree([parked, rolloutNode({ ...healthy, ...change })]))
    assert.equal(result.canary?.stable?.ready, undefined)
  }
  for (const extra of [
    [replicaSet(stable, 4, 4, { ...rollout, uid: 'foreign' })],
    [replicaSet(candidate, 1, 1)],
    [replicaSet(stable, 4, 4), replica(stable, 1, false)],
  ]) assert.equal((await status(tree([parked, current, ...extra]))).canary?.stable?.ready, undefined)
})

test('a missing, ambiguous, mismatched or stale Rollout cannot attest health', async () => {
  for (const nodes of [
    [parked], [rolloutNode()], [parked, rolloutNode(), { ...rolloutNode(), uid: 'also' }],
    [parked, { ...rolloutNode(), namespace: 'other' }], [parked, node('Rollout', rollout.name)],
    [parked, rolloutNode({ observedGeneration: '3' })],
    [parked, rolloutNode({ workloadObservedGeneration: '2' })],
    [parked, rolloutNode({ workloadObservedGeneration: 2 })],
  ]) assert.equal((await status(tree(nodes))).canary, undefined)
})

test('readiness needs linked sets and refuses conflicting pod evidence', async () => {
  const { canary } = await status(tree([
    parked, rolloutNode(), replicaSet(stable, 3, 3, { ...rollout, uid: 'foreign' }),
    replicaSet(candidate, 1, 1), replica(candidate, 1, false),
  ]))
  assert.equal(canary?.stable?.ready, undefined)
  assert.equal(canary?.candidate?.ready, undefined)
  const fromPods = await status(tree([
    parked, rolloutNode(), replicaSet(candidate), replica(candidate, 1, true),
  ]))
  assert.equal(fromPods.canary?.candidate?.ready, 1)
})

test('development uses its own Deployment readiness and never assumes a canary', async () => {
  const { canary, deployment } = await status(developmentTree([]), development)
  assert.equal(canary, undefined)
  assert.equal(deployment?.desired, 1)
  assert.equal(deployment.ready, 1)
})

test('a separate authorised Rollout can complete only a matching partial tree node', async () => {
  const partial = node('Rollout', rollout.name)
  const full = {
    ...rolloutNode().object, kind: 'Rollout',
    metadata: { ...rollout, generation: 4 },
  }
  async function fromHost(data: unknown, nodes: object[]) {
    const { host, calls } = reader(responses({ tree: ready(tree(nodes)), rollout: ready(data) }))
    const result = await investigate({ context: scope, host, view: 'canary' }, new AbortController().signal)
    assert.ok(result)
    return { status: canaryOf(result.resources), calls }
  }
  const completed = await fromHost(full, [parked, partial])
  assert.equal(completed.status?.progress.phase, 'Paused')
  assert.equal(completed.calls.filter(call => call.source === 'rollout').length, 1)
  for (const change of [{ uid: 'previous' }, { namespace: 'other' },
    { labels: { 'openchoreo.dev/component': 'foreign' } }]) {
    const different = await fromHost({ ...full, metadata: { ...full.metadata, ...change } }, [parked, partial])
    assert.equal(different.status, undefined)
  }
  const unsupported = node('Rollout', rollout.name, {
    spec: { workloadRef: { kind: 'StatefulSet', apiVersion: 'apps/v1', name: rollout.name } },
  })
  for (const incomplete of [[parked], [partial], [parked, partial, { ...partial, uid: 'duplicate' }],
    [parked, unsupported]]) {
    const ambiguous = await fromHost(full, incomplete)
    assert.equal(ambiguous.status, undefined)
    assert.equal(ambiguous.calls.some(call => call.source === 'rollout'), false)
  }
})
