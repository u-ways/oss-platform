import assert from 'node:assert/strict'
import { test } from 'node:test'
import { canaryOf, recoveryOf } from '../../../platform/portal/operations/canary'
import { investigate } from '../../../platform/portal/operations/read'
import { binding, node, reader, ready, responses, runtime, scope, tree } from './fixtures'
import type { Responses } from './fixtures'
import {
  aborted, abortTree, analysisName, analysisRun, candidate, parked, pausedTree, replica, replicaSet,
  rollout, rolloutNode, stable, windowEnd, windowStart,
} from './production'

async function evidence(value: unknown, sources: Responses = {}) {
  const { host, calls } = reader(responses({ tree: ready(value), ...sources }))
  const data = await investigate({ context: scope, host, view: 'canary' }, new AbortController().signal)
  assert.ok(data)
  const canary = canaryOf(data.resources)
  assert.ok(canary)
  return { calls, data, recovery: recoveryOf(canary, data) }
}

test('only the matching current analysis may request a counter', async () => {
  const current = analysisRun()
  const analysis = ready(current)
  const metrics = ready({ namespace: runtime, revision: candidate, requests: 0, windowStart, windowEnd })
  const { data, calls } = await evidence(pausedTree(), { analysis, metrics })
  assert.equal(data.analysis?.name, analysisName)
  assert.equal(data.analysis.phase, 'Running')
  assert.equal(data.traffic?.requests, 0)
  assert.deepEqual(calls.map(call => call.source), ['component', 'binding', 'tree', 'analysis', 'metrics'])
  assert.ok(calls.every(call => call.scope.component === scope.component))
  for (const change of [
    { namespace: 'elsewhere' }, { ownerReferences: [] }, { ownerReferences: [{ ...rollout, uid: 'previous' }] },
    { labels: { 'rollouts-pod-template-hash': stable } },
  ]) {
    const source = ready({ ...current, metadata: { ...current.metadata, ...change } })
    const other = await evidence(pausedTree(), { analysis: source, metrics })
    assert.equal(other.data.analysis, undefined)
    assert.equal(other.calls.some(call => call.source === 'metrics'), false)
  }
})

test('a linked run in the tree takes priority, unverifiable and denied counters stay unknown', async () => {
  const run = node('AnalysisRun', analysisName, analysisRun(), [rollout])
  const value = tree([parked, rolloutNode(), run])
  const { data, calls } = await evidence(value, { metrics: { state: 'denied' } })
  assert.equal(calls.some(call => call.source === 'analysis'), false)
  assert.equal(data.sources.metrics?.state, 'denied')
  assert.equal(data.traffic, undefined)
  assert.equal(data.analysis?.metrics[1].sample?.value, 1)
  const previous = await evidence(tree([parked, rolloutNode({
    canary: { currentBackgroundAnalysisRunStatus: { name: 'new-run', status: 'Pending' } },
  }), run]))
  assert.equal(previous.data.analysis, undefined)
  assert.equal(previous.data.traffic, undefined)
})

test('abort, restoration, Degraded phase and binding changes are separate observations', async () => {
  const pending = await evidence(abortTree(true))
  assert.deepEqual(pending.recovery, { restored: false, unchanged: true })
  const restored = await evidence(abortTree())
  assert.deepEqual(restored.recovery, { restored: true, unchanged: true })
  assert.equal(canaryOf(restored.data.resources)?.progress.phase, 'Degraded')
  const later = binding()
  later.status.lastSpecUpdateTime = '2026-12-10T13:11:00Z'
  assert.equal((await evidence(abortTree(), { binding: ready(later) })).recovery?.unchanged, false)
  const earlier = { state: 'ready', data: binding(), observedAt: windowEnd } as const
  assert.equal((await evidence(abortTree(), { binding: earlier })).recovery?.unchanged, false)
  const normal = await evidence(pausedTree())
  assert.equal(normal.recovery, undefined)
})

test('no restoration without proof of a drained candidate, even when it has zero ready pods', async () => {
  const terminating = replica(candidate, 1, false)
  Object.assign(terminating.object, { metadata: { deletionTimestamp: windowEnd } })
  for (const nodes of [
    [replicaSet(stable, 4, 4)],
    [replicaSet(stable, 4, 4), replicaSet(candidate, undefined, 0)],
    [replicaSet(stable, 4, 4), replicaSet(candidate, 0, 0), terminating],
    [replicaSet(stable, 4, 3), replicaSet(candidate, 0, 0)],
    [replicaSet(stable, 4, 4), replica(stable, 1, false), replicaSet(candidate, 0, 0)],
    [replicaSet(stable, 4, 4), replicaSet(candidate, 1, 0)],
  ]) {
    const { recovery } = await evidence(tree([parked, rolloutNode(aborted), ...nodes]))
    assert.equal(recovery?.restored, false)
  }
})

test('an initial rollout without a stable hash cannot imply a candidate or query its metrics', async () => {
  const { calls, data } = await evidence(tree([parked, rolloutNode({ stableRS: undefined })]))
  assert.equal(canaryOf(data.resources)?.candidate, undefined)
  assert.equal(canaryOf(data.resources)?.progress.target, undefined)
  assert.deepEqual(calls.map(call => call.source), ['component', 'binding', 'tree'])
})

test('a run from before the binding update or with a conflicting phase cannot provide traffic evidence', async () => {
  const previous = analysisRun()
  previous.metadata.creationTimestamp = '2026-12-10T12:00:00Z'
  const stale = await evidence(pausedTree(), { analysis: ready(previous) })
  assert.equal(stale.data.analysis, undefined)
  const mismatch = await evidence(tree([parked, rolloutNode({
    canary: { currentBackgroundAnalysisRunStatus: { name: analysisName, status: 'Failed' } },
  })]), { analysis: ready(analysisRun()) })
  assert.equal(mismatch.data.analysis, undefined)
  assert.ok(mismatch.calls.every(item => item.source !== 'metrics'))
})
