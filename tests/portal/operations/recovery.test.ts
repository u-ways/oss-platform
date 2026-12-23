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
  const requests = ready({ namespace: runtime, revision: candidate, requests: 0, windowStart, windowEnd })
  const { data, calls } = await evidence(pausedTree(), { analysis, requests })
  assert.equal(data.analysis?.name, analysisName)
  assert.equal(data.analysis.phase, 'Running')
  assert.equal(data.traffic?.requests, 0)
  assert.deepEqual(calls.map(call => call.source), ['component', 'binding', 'tree', 'analysis', 'requests'])
  assert.ok(calls.every(call => call.scope.component === scope.component))
  for (const change of [
    { namespace: 'elsewhere' }, { ownerReferences: [] }, { ownerReferences: [{ ...rollout, uid: 'previous' }] },
    { labels: { 'rollouts-pod-template-hash': stable } },
  ]) {
    const source = ready({ ...current, metadata: { ...current.metadata, ...change } })
    const other = await evidence(pausedTree(), { analysis: source, requests })
    assert.equal(other.data.analysis, undefined)
    assert.equal(other.calls.some(call => call.source === 'requests'), false)
  }
})

test('a linked run in the tree takes priority, unverifiable and denied counters stay unknown', async () => {
  const run = node('AnalysisRun', analysisName, analysisRun(), [rollout])
  const value = tree([parked, rolloutNode(), run])
  const { data, calls } = await evidence(value, { requests: { state: 'denied' } })
  assert.equal(calls.some(call => call.source === 'analysis'), false)
  assert.equal(data.sources.requests?.state, 'denied')
  assert.equal(data.traffic, undefined)
  assert.equal(data.analysis?.metrics[1].sample?.value, 1)
  const previous = await evidence(tree([parked, rolloutNode({
    canary: { currentBackgroundAnalysisRunStatus: { name: 'new-run', status: 'Pending' } },
  }), run]))
  assert.equal(previous.data.analysis, undefined)
  assert.equal(previous.data.traffic, undefined)
})

test('a supplemental run cannot resolve multiple current matches, and older runs are ignored', async () => {
  const current = analysisRun()
  const second = analysisRun()
  const firstNode = node('AnalysisRun', analysisName, current, [rollout])
  const secondNode = node('AnalysisRun', 'api-other', second, [rollout])
  Object.assign(second.metadata, { name: secondNode.name, uid: secondNode.uid })
  const value = tree([parked, rolloutNode(), firstNode, secondNode])
  const ambiguous = await evidence(value, {
    analysis: ready(current),
    requests: ready({ namespace: runtime, revision: candidate, requests: 0, windowStart, windowEnd }),
  })
  assert.equal(ambiguous.data.analysis, undefined)
  assert.equal(ambiguous.data.traffic, undefined)
  assert.ok(ambiguous.calls.every(call => call.source !== 'analysis' && call.source !== 'requests'))
  second.metadata.creationTimestamp = '2026-12-10T12:00:00Z'
  const unique = await evidence(value)
  assert.equal(unique.data.analysis?.name, analysisName)
  assert.ok(unique.calls.every(call => call.source !== 'analysis'))
})

test('a supplemental analysis can complete a visible run only with the same identity', async () => {
  const run = analysisRun()
  const partial = node('AnalysisRun', analysisName, { metadata: run.metadata }, [rollout])
  const value = tree([parked, rolloutNode(), partial])
  const completed = await evidence(value, { analysis: ready(run) })
  assert.equal(completed.data.analysis?.name, analysisName)
  assert.ok(completed.calls.every(call => call.signal === completed.calls[0].signal))
  const replacement = ready({ ...run, metadata: { ...run.metadata, uid: 'replacement' } })
  const conflict = await evidence(value, { analysis: replacement })
  assert.equal(conflict.data.analysis, undefined)
  assert.equal(conflict.data.sources.analysis?.state, 'unverified')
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

test('an abort from a separate Rollout read needs replica counts observed since that abort', async () => {
  const earlier = tree([
    parked, node('Rollout', rollout.name), replicaSet(stable, 4, 4), replicaSet(candidate, 0, 0),
  ])
  const full = { ...rolloutNode(aborted).object, kind: 'Rollout', metadata: { ...rollout, generation: 4 } }
  const stale = await evidence(earlier, {
    tree: { state: 'ready', data: earlier, observedAt: windowEnd }, rollout: ready(full),
  })
  assert.equal(stale.data.sources.rollout?.state, 'ready')
  assert.equal(stale.recovery?.restored, false)
  const current = await evidence(earlier, { rollout: ready(full) })
  assert.equal(current.recovery?.restored, true)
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

test('an initial rollout without a stable hash cannot imply a candidate or query its requests', async () => {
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
  assert.ok(mismatch.calls.every(item => item.source !== 'requests'))
})
