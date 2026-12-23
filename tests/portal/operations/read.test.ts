import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { PortalHost, PortalResult } from '../../../platform/portal/contract'
import { investigate } from '../../../platform/portal/operations/read'
import { binding, component, marker, observedAt, pod, reader, ready, ref, responses, scope, tree } from './fixtures'

function inspect(host: PortalHost, context = scope, signal = new AbortController().signal, timeout?: number) {
  return investigate({ context, host, view: 'diagnostics' }, signal, timeout)
}

test('an invalid selection cannot issue a read', async () => {
  const { host, calls } = reader(responses())
  for (const change of [{ environment: '' }, { namespace: '../admin' }, { project: '' },
    { component: 'a#b' }, { environment: 'qa.internal' }, { environment: 'QA' }]) {
    assert.equal((await inspect(host, { ...scope, ...change }))?.component, undefined)
  }
  assert.deepEqual(calls, [])
})

test('only an environment the signed-in host can resolve leads to operational reads', async () => {
  const denied = reader({ component: { state: 'denied' } })
  const unknown = await inspect(denied.host, { ...scope, environment: 'unknown' })
  assert.deepEqual(denied.calls.map(item => item.source), ['component'])
  assert.equal(unknown?.binding, undefined)
  const qa = { ...scope, environment: 'qa' }
  const visible = reader(responses({}, qa.environment))
  const result = await inspect(visible.host, qa)
  assert.equal(result?.binding?.name, binding(qa.environment).metadata.name)
  assert.equal(result?.resources[0]?.uid, pod.uid)
  assert.ok(visible.calls.every(call => call.scope.environment === qa.environment))
})

test('unknown, ambiguous and similarly named components stop before reading a binding', async () => {
  for (const result of [
    { state: 'empty' } as const, ready([component, component]), ready({ items: [component, component] }),
    ready({ ...component, metadata: { ...component.metadata, namespace: 'other' } }),
    ready({ ...component, spec: { owner: { projectName: 'other' } } }),
    ready({ ...component, metadata: { ...component.metadata, name: 'similar' } }),
  ]) {
    const { host, calls } = reader(responses({ component: result }))
    assert.equal((await inspect(host))?.component, undefined)
    assert.deepEqual(calls.map(call => call.source), ['component'])
  }
})

test('a unique binding must agree on namespace, project, component and environment', async () => {
  const b = binding()
  for (const data of [[b, b], binding('staging'), { ...b, metadata: { ...b.metadata, namespace: 'elsewhere' } },
    ...[{ componentName: 'other' }, { projectName: 'other' }].map(change =>
      ({ ...b, spec: { ...b.spec, owner: { ...b.spec.owner, ...change } } }))]) {
    const { host, calls } = reader(responses({ binding: ready(data) }))
    assert.equal((await inspect(host))?.sources.binding?.state, 'unverified')
    assert.deepEqual(calls.map(call => call.source), ['component', 'binding'])
  }
})

test('only the selected binding and release can lead to resource events', async () => {
  const value = tree([pod])
  for (const data of [{ ...value, bindingName: 'other' }, { ...value, releaseName: 'previous' },
    tree([pod, pod]), { ...value, renderedReleases: [...value.renderedReleases, ...value.renderedReleases] }]) {
    const { host, calls } = reader(responses({ tree: ready(data) }))
    assert.equal((await inspect(host))?.sources.tree?.state, 'unverified')
    assert.deepEqual(calls.map(call => call.source), ['component', 'binding', 'metrics', 'tree'])
  }
})

test('scope is preserved and projections discard arbitrary messages, credentials and foreign events', async () => {
  const warning = { type: 'Warning', reason: 'BackOff', count: 2, lastTimestamp: observedAt, message: marker }
  const { host, calls } = reader(responses({
    tree: ready(tree([pod, { ...ref('Secret', 'private'), object: { data: marker } }])),
    events: ready([
      { ...ref('Pod', pod.name), events: [warning, { ...warning, reason: marker }] },
      { ...ref('Pod', pod.name), uid: 'previous', events: [warning] },
      { ...ref('Pod', pod.name), namespace: 'other', events: [warning] },
    ]),
  }))
  const result = await inspect(host)
  assert.deepEqual(calls.map(call => call.source), ['component', 'binding', 'metrics', 'tree', 'events'])
  for (const call of calls) assert.deepEqual(call.scope, scope)
  assert.equal(result?.resources.length, 1)
  assert.deepEqual(result?.warnings, [{
    uid: pod.uid, reason: 'BackOff', count: 2, at: new Date(observedAt).toISOString(),
  }])
  assert.equal(result?.sources.tree?.observedAt, new Date(observedAt).toISOString())
  assert.doesNotMatch(JSON.stringify(result), /PRIVATE_FIXTURE_VALUE|Secret|previous/)
})

test('denied, stale, empty and unavailable sources never reuse previous data or broaden access', async () => {
  for (const state of ['denied', 'stale', 'empty', 'unavailable'] as const) {
    const { host, calls } = reader(responses({ tree: { state, data: tree([pod]), observedAt } }))
    const result = await inspect(host)
    assert.equal(result?.binding?.name, binding().metadata.name)
    assert.deepEqual(result?.resources, [])
    assert.equal(result?.sources.tree?.state, state)
    assert.deepEqual(calls.map(item => item.source), ['component', 'binding', 'metrics', 'tree'])
  }
  const { host, calls } = reader(responses({ component: { state: 'denied' } }))
  assert.equal((await inspect(host))?.sources.component?.state, 'denied')
  assert.equal(calls.length, 1)
})

test('the timeout aborts the slow read and preserves the binding even if transport ignores cancellation', async () => {
  const { host } = reader(responses())
  const read = host.read
  let late: ((result: PortalResult) => void) | undefined
  let slow: AbortSignal | undefined
  host.read = (source, context, signal) => {
    if (source !== 'tree') return read(source, context, signal)
    slow = signal
    return new Promise(resolve => { late = resolve })
  }
  const result = await inspect(host, scope, undefined, 10)
  assert.equal(slow?.aborted, true)
  assert.equal(result?.sources.tree?.state, 'unavailable')
  assert.ok(result?.binding)
  late?.(ready(tree([pod])))
  await Promise.resolve()
  assert.deepEqual(result.resources, [])
})

test('cancelled account or environment reads settle without publishing a late result', async () => {
  const { host, calls } = reader(responses())
  const controller = new AbortController()
  let late: ((result: PortalResult) => void) | undefined
  const pending = inspect({ ...host, read: () => new Promise(resolve => { late = resolve }) },
    scope, controller.signal)
  controller.abort()
  const next = await inspect(host, { ...scope, environment: 'development' })
  late?.(ready(component))
  assert.equal(await pending, undefined)
  assert.equal(next?.binding, undefined)
  assert.ok(calls.every(call => call.scope.environment === 'development'))
  const failed = await inspect({ ...host, read: async () => { throw new Error(marker) } })
  assert.equal(failed?.sources.component?.state, 'unavailable')
  assert.ok(!JSON.stringify(failed).includes(marker))
})

test('lags in release reconciliation do not attribute the previous tree to a new binding', async () => {
  const newer = binding()
  newer.metadata.generation++
  const readyOnly = { ...newer, status: { ...newer.status, observedGeneration: undefined } }
  const unsynced = binding()
  unsynced.status.conditions.push({ ...unsynced.status.conditions[0], type: 'ReleaseSynced' })
  for (const value of [newer, readyOnly, unsynced]) {
    const { host, calls } = reader(responses({ binding: ready(value) }))
    assert.equal((await inspect(host))?.binding?.pending, true)
    assert.deepEqual(calls.map(item => item.source), ['component', 'binding'])
  }
})

test('the Ready condition alone can confirm that the controller observed this generation', async () => {
  const current = binding()
  const { host } = reader(responses({
    binding: ready({ ...current, status: { ...current.status, observedGeneration: undefined } }),
  }))
  const result = await inspect(host)
  assert.equal(result?.binding?.reconciled, true)
  assert.equal(result?.resources[0]?.name, pod.name)
})

test('conflicting environment labels or a different rendered binding exclude the resource', async () => {
  const foreign = { ...pod, object: { metadata: { labels: { 'openchoreo.dev/environment': 'staging' } } } }
  const stale = tree([pod])
  stale.renderedReleases[0].name = 'other-binding'
  for (const invalid of [tree([foreign]), stale]) {
    const { host } = reader(responses({ tree: ready(invalid) }))
    assert.deepEqual((await inspect(host))?.resources, [])
  }
})

test('progress preserves verified evidence while optional events are still pending', async () => {
  const { host } = reader(responses())
  const snapshots: string[] = []
  const result = await investigate({ context: scope, host, view: 'diagnostics' },
    new AbortController().signal, 500, progress => {
      assert.equal(progress.binding?.name, binding().metadata.name)
      if (progress.pending?.includes('events')) assert.equal(progress.resources[0]?.uid, pod.uid)
      assert.equal(progress.sources.events, undefined)
      snapshots.push(...progress.pending ?? [])
    })
  assert.deepEqual([...new Set(snapshots)], ['metrics', 'tree', 'events'])
  assert.equal(result?.sources.events?.state, 'ready')
  assert.equal(result?.pending, undefined)
})

test('a denied binding hides protected operational detail for every operations view', async () => {
  for (const view of ['architecture', 'canary', 'diagnostics'] as const) {
    const { host, calls } = reader(responses({ binding: { state: 'denied' } }))
    const result = await investigate({ context: scope, host, view }, new AbortController().signal)
    assert.deepEqual(calls.map(item => item.source), ['component', 'binding'])
    assert.equal(result?.binding, undefined)
    assert.equal(result?.workload, undefined)
    assert.deepEqual(result?.resources, [])
  }
})

test('no operational read or callback is dispatched after cancellation', async () => {
  const controller = new AbortController()
  const { host, calls } = reader(responses())
  const result = await investigate({ context: scope, host, view: 'diagnostics' }, controller.signal, 500,
    progress => { if (progress.pending?.includes('events')) controller.abort() })
  assert.equal(result, undefined)
  assert.deepEqual(calls.map(call => call.source), ['component', 'binding', 'metrics', 'tree'])
})

test('the binding and its evidence share one host snapshot per investigation', async () => {
  const { host, calls } = reader(responses())
  await inspect(host)
  await inspect(host)
  const runtime = calls.filter(call => ['binding', 'tree', 'events'].includes(call.source))
  assert.equal(runtime.length, 6)
  const first = runtime[0].signal
  const second = runtime[3].signal
  assert.notEqual(first, second)
  assert.ok(runtime.slice(0, 3).every(call => call.signal === first))
  assert.ok(runtime.slice(3).every(call => call.signal === second))
})

test('timing out a parallel Workload request preserves the verified runtime snapshot', async () => {
  const { host, calls } = reader(responses())
  const read = host.read
  let workloadSignal: AbortSignal | undefined
  host.read = (source, context, signal) => {
    if (source !== 'workload') return read(source, context, signal)
    workloadSignal = signal
    return new Promise(() => {})
  }
  const data = await investigate({ context: scope, host, view: 'architecture' }, new AbortController().signal, 20)
  assert.equal(workloadSignal?.aborted, true)
  assert.equal(data?.sources.workload?.state, 'unavailable')
  assert.equal(data?.sources.tree?.state, 'ready')
  assert.equal(data?.resources[0]?.uid, pod.uid)
  const snapshot = calls.find(call => call.source === 'binding')?.signal
  assert.equal(snapshot?.aborted, false)
  assert.equal(calls.find(call => call.source === 'events')?.signal, snapshot)
})

test('opaque resource IDs retain their case across nodes, owner references and events', async () => {
  const deployment = { ...ref('Deployment', 'api'), uid: 'uid-Deployment-api' }
  const replica = { ...ref('ReplicaSet', 'api-new'), uid: 'uid-ReplicaSet-api_new' }
  const instance = { ...pod, uid: 'uid-Pod-api-pod', parentRefs: [replica] }
  const { host } = reader(responses({
    tree: ready(tree([deployment, { ...replica, parentRefs: [deployment] }, instance])),
    events: ready([instance.uid, instance.uid.toLowerCase()].map(uid => ({
      ...ref('Pod', pod.name), uid, events: [{ type: 'Warning', reason: 'Failed', lastTimestamp: observedAt }],
    }))),
  }))
  const result = await inspect(host)
  assert.deepEqual(result?.resources.map(item => item.uid), [deployment.uid, replica.uid, instance.uid])
  assert.deepEqual(result?.resources[1]?.parents, [deployment])
  assert.deepEqual(result?.resources[2]?.parents, [replica])
  assert.deepEqual(result?.warnings.map(item => item.uid), [instance.uid])
})

test('a distinct RenderedRelease must match the plane name, ownership and environment', async () => {
  const value = tree([pod])
  const name = 'rendered-payments-api'
  const rendered = {
    metadata: { name, namespace: scope.namespace },
    spec: { owner: binding().spec.owner, targetPlane: 'dataplane', environmentName: scope.environment },
  }
  function fromPlane(renderedRelease: unknown) {
    const result = { ...value, renderedReleases: [{ ...value.renderedReleases[0], name, renderedRelease }] }
    return reader(responses({ tree: ready(result) }))
  }
  const valid = fromPlane(rendered)
  assert.equal((await inspect(valid.host))?.resources[0]?.uid, pod.uid)
  for (const conflicting of [
    { ...rendered, metadata: { ...rendered.metadata, name: 'another' } },
    { ...rendered, metadata: { ...rendered.metadata, namespace: 'elsewhere' } },
    { ...rendered, spec: { ...rendered.spec, targetPlane: 'workflowplane' } },
    { ...rendered, spec: { ...rendered.spec, owner: { ...rendered.spec.owner, projectName: 'another' } } },
    { ...rendered, spec: { ...rendered.spec, environmentName: 'development' } },
  ]) {
    const { host, calls } = fromPlane(conflicting)
    assert.equal((await inspect(host))?.sources.tree?.state, 'unverified')
    assert.ok(calls.every(call => call.source !== 'events'))
  }
})
