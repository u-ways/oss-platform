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

test('a missing, ambiguous, mismatched or stale Rollout cannot attest health', async () => {
  for (const nodes of [
    [parked], [rolloutNode()], [parked, rolloutNode(), { ...rolloutNode(), uid: 'also' }],
    [parked, { ...rolloutNode(), namespace: 'other' }], [parked, node('Rollout', rollout.name)],
    [parked, rolloutNode({ observedGeneration: '3' })],
    [parked, rolloutNode({ workloadObservedGeneration: '2' })],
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
