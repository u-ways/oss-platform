import assert from 'node:assert/strict'
import { test } from 'node:test'
import { diagnose } from '../../../platform/portal/operations/diagnostics'
import { investigate } from '../../../platform/portal/operations/read'
import {
  binding, deploy, development, developmentTree, eventFor, failingPod, marker, node,
  reader, ready, ref, responses, revision, scope, set,
} from './fixtures'
import { abortTree } from './production'

async function findings(pods: object[], events: object[], condition = {}) {
  const b = binding(development.environment)
  Object.assign(b.status.conditions[0], condition)
  const { host } = reader(responses({
    binding: ready(b), tree: ready(developmentTree(pods)), events: ready(events),
  }, development.environment))
  const data = await investigate({ context: development, host, view: 'diagnostics' }, new AbortController().signal)
  assert.ok(data)
  assert.ok(!JSON.stringify(data).includes(marker))
  return diagnose(data, development)
}

test('current waiting status wins over generic readiness and groups matching warnings once', async () => {
  const report = await findings([failingPod('api-a')], [
    eventFor('api-a', 'ImagePullBackOff', '04', 2), eventFor('api-a', 'ErrImagePull', '05'),
    eventFor('api-a', 'Failed', '06'), eventFor('api-a', 'Failed', '07', 3),
    eventFor('api-b', 'ImagePullBackOff', '08'),
  ])
  assert.equal(report.primary?.reason, 'ImagePullBackOff')
  assert.equal(report.primary.resource, 'Pod api-a')
  assert.match(report.primary.next, /published image tag and package visibility/)
  assert.equal(report.primary.count, 3)
  assert.equal(report.primary.at, '2026-12-10T13:05:00.000Z')
  assert.deepEqual(report.failures, [])
  assert.deepEqual(report.warnings, [{ pod: 'api-a', reason: 'Failed', at: '2026-12-10T13:07:00.000Z', count: 4 }])
})

test('a current admission denial leads with a known constraint and keeps supporting failures', async () => {
  const report = await findings([failingPod('api-a')], [eventFor('api-a', 'ErrImagePull')], {
    message: 'admission webhook "validation.gatekeeper.sh" denied the request: [enforce-code-coverage-simple] ' + marker,
  })
  assert.equal(report.primary?.denial?.constraint, 'enforce-code-coverage-simple')
  assert.equal(report.failures[0].reason, 'ImagePullBackOff')
  const unknown = await findings([], [], { reason: 'AdmissionDenied', constraint: marker })
  assert.ok(unknown.primary?.denial)
  assert.equal(unknown.primary.denial.constraint, undefined)
})

test('old revisions, mismatched controllers and separate dry runs cannot diagnose a release', async () => {
  const old = ref('ReplicaSet', 'previous')
  const report = await findings([
    node('ReplicaSet', old.name, { metadata: revision(1) }, [deploy]),
    failingPod('old-pod', 'ImagePullBackOff', old),
    failingPod('wrong-uid', 'ImagePullBackOff', { ...set, uid: 'another' }),
    node('Pod', 'running', {}, [set]),
  ], [eventFor('old-pod', 'ErrImagePull'), eventFor('running', 'FailedAdmission')], {
    message: 'dry-run admission webhook "validation.gatekeeper.sh" denied the request',
  })
  assert.equal(report.primary?.title, 'The binding is not ready')
  assert.match(report.primary.next, /binding conditions/)
  assert.deepEqual(report.warnings, [])
  assert.deepEqual(report.failures, [])
})

test('a stale generation or a rejection for a previous release cannot override a current pod', async () => {
  for (const condition of [{ observedGeneration: 6 }, { releaseName: 'previous' }]) {
    const report = await findings([failingPod('api-a')], [], { ...condition, reason: 'AdmissionDenied' })
    assert.equal(report.primary?.reason, 'ImagePullBackOff')
  }
})

test('sorts by latest corroboration, then identity, and never infers a cause from earlier events', async () => {
  const pods = [failingPod('b', 'CrashLoopBackOff'), failingPod('a'), node('Pod', 'c', {}, [set])]
  const a = eventFor('a', 'ImagePullBackOff')
  const b = eventFor('b', 'CrashLoopBackOff', '05')
  assert.equal((await findings(pods, [a, b])).primary?.resource, 'Pod b')
  assert.equal((await findings(pods, [])).primary?.resource, 'Pod a')
  const none = await findings([pods[2]], [eventFor('c', 'ImagePullBackOff')], { status: 'True' })
  assert.equal(none.primary, undefined)
  assert.equal(none.warnings.length, 1)
})

test('a generationless rejection from before a spec change is not attributed to the new release', async () => {
  const b = binding(development.environment)
  const { host } = reader(responses({
    binding: ready({
      ...b, metadata: { ...b.metadata, generation: undefined },
      status: {
        ...b.status, observedGeneration: undefined,
        conditions: [{
          type: 'Ready', status: 'False', reason: 'AdmissionDenied',
          lastTransitionTime: '2026-12-10T12:00:00Z',
        }],
      },
    }),
    tree: { state: 'unavailable' },
  }, development.environment))
  const data = await investigate({ context: development, host, view: 'diagnostics' }, new AbortController().signal)
  assert.ok(data)
  assert.equal(diagnose(data, development).primary?.denial, undefined)
})

test('a Ready generation on its own excludes denials from older conditions', async () => {
  const b = binding(development.environment)
  const [current] = b.status.conditions
  const { host } = reader(responses({
    binding: ready({
      ...b, metadata: { ...b.metadata, generation: undefined },
      status: {
        ...b.status, observedGeneration: undefined,
        conditions: [current, { ...current, type: 'ResourcesReady', observedGeneration: 6, reason: 'AdmissionDenied' }],
      },
    }),
    tree: { state: 'unavailable' },
  }, development.environment))
  const data = await investigate({ context: development, host, view: 'diagnostics' }, new AbortController().signal)
  assert.ok(data)
  assert.equal(diagnose(data, development).primary?.title, 'The binding is not ready')
  assert.equal(data.binding?.reconciled, false)
})

test('object owner references work without tree parents but conflicting parents cannot identify the current set', async () => {
  const fromOwner = failingPod('owner-only')
  fromOwner.parentRefs = []
  Object.assign(fromOwner.object, { metadata: { ownerReferences: [{ ...set, namespace: undefined, controller: true }] } })
  assert.equal((await findings([fromOwner], [])).primary?.resource, 'Pod owner-only')
  fromOwner.parentRefs = [{ ...set, uid: 'unrelated' }]
  assert.equal((await findings([fromOwner], [])).primary?.title, 'The binding is not ready')
})

test('an observed abort is visible even when the parked binding reports Ready', async () => {
  const b = binding()
  b.status.conditions[0].status = 'True'
  const { host } = reader(responses({ binding: ready(b), tree: ready(abortTree()) }))
  const data = await investigate({ context: scope, host, view: 'diagnostics' }, new AbortController().signal)
  assert.ok(data)
  const { primary } = diagnose(data, scope)
  assert.equal(primary?.title, 'The canary was aborted')
  assert.equal(primary.inspect, 'canary')
  assert.match(primary.next, /stable readiness/)
})

test('a failing connection points to the declared dependencies without inferring a pod failure', async () => {
  const report = await findings([], [], { type: 'ConnectionsResolved' })
  assert.equal(report.primary?.title, 'A connection is unresolved')
  assert.equal(report.primary.inspect, 'architecture')
})

test('a single pod reporting both image pull states has one finding', async () => {
  const current = failingPod('api-a')
  Object.assign(current.object, { status: { containerStatuses: [
    { state: { waiting: { reason: 'ErrImagePull' } } },
    { state: { waiting: { reason: 'ImagePullBackOff' } } },
  ] } })
  const report = await findings([current], [eventFor('api-a', 'ErrImagePull')])
  assert.equal(report.primary?.reason, 'ImagePullBackOff')
  assert.equal(report.primary.count, 1)
  assert.deepEqual(report.failures, [])
})

test('a summary with an older Ready condition cannot obscure a newer unsynchronised release', async () => {
  const b = binding(development.environment)
  const [current] = b.status.conditions
  const old = {
    ...current, observedGeneration: 6, reason: 'AdmissionDenied', lastTransitionTime: '2026-12-10T12:00:00Z',
  }
  for (const conditions of [[old], [old, { ...current, type: 'ReleaseSynced' }]]) {
    const { host, calls } = reader(responses({
      binding: ready({
        ...b, metadata: { ...b.metadata, generation: undefined },
        status: { ...b.status, observedGeneration: undefined, conditions },
      }),
    }, development.environment))
    const data = await investigate({ context: development, host, view: 'diagnostics' }, new AbortController().signal)
    assert.ok(data)
    assert.equal(diagnose(data, development).primary?.denial, undefined)
    if (conditions.length > 1) {
      assert.equal(data.binding?.pending, true)
      assert.equal(data.binding?.conditions[0]?.type, 'ReleaseSynced')
      assert.deepEqual(calls.map(call => call.source), ['component', 'binding'])
    }
  }
})
