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
    { component: 'a#b' }, { environment: 'unknown' }]) {
    assert.equal((await inspect(host, { ...scope, ...change }))?.component, undefined)
  }
  assert.deepEqual(calls, [])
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
    assert.deepEqual(calls.map(call => call.source), ['component', 'binding', 'tree'])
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
  assert.deepEqual(calls.map(call => call.source), ['component', 'binding', 'tree', 'events'])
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
    assert.equal(calls.length, 3)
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
  const unsynced = binding()
  unsynced.status.conditions.push({ ...unsynced.status.conditions[0], type: 'ReleaseSynced' })
  for (const value of [newer, unsynced]) {
    const { host, calls } = reader(responses({ binding: ready(value) }))
    assert.equal((await inspect(host))?.binding?.pending, true)
    assert.deepEqual(calls.map(item => item.source), ['component', 'binding'])
  }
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
