import assert from 'node:assert/strict'
import { test } from 'node:test'
import { relationships } from '../../../platform/portal/operations/relationships'
import { investigate } from '../../../platform/portal/operations/read'
import { architectureTree, owned, route, routeLabels, service, workload } from './architecture'
import { marker, node, reader, ready, responses, scope, tree } from './fixtures'
import type { Responses } from './fixtures'

async function explore(overrides: Responses = {}) {
  const { host, calls } = reader(responses({
    component: ready(owned), workload: ready(workload), tree: ready(architectureTree()), ...overrides,
  }))
  const data = await investigate({ context: scope, host, view: 'architecture' }, new AbortController().signal)
  assert.ok(data)
  for (const call of calls) assert.deepEqual(call.scope, scope)
  assert.ok(!JSON.stringify(data).includes(marker))
  return { data, links: relationships(data, scope) }
}

test('declared ownership, endpoints and dependencies keep their native identity', async () => {
  const { data, links } = await explore()
  assert.equal(data.component?.owner, 'group:default/team-payments')
  assert.deepEqual(data.workload?.endpoints, [{ name: 'http', protocol: 'HTTP', port: 8080 }])
  assert.deepEqual(data.workload?.connections, [{ project: 'invoices', component: 'receipts', endpoint: 'api' }])
  assert.deepEqual(data.workload?.resources, ['ledger'])
  assert.equal(links.length, 2)
  const [rollout, backend] = links
  assert.equal(rollout.source.kind, 'Rollout')
  assert.equal(rollout.field, 'spec.workloadRef')
  assert.equal(rollout.resource?.kind, 'Deployment')
  assert.equal(backend.field, 'spec.rules[].backendRefs')
  assert.equal(backend.source.kind, 'HTTPRoute')
  assert.equal(backend.resource?.uid, service.uid)
  assert.equal(backend.difference, undefined)
  assert.ok(!JSON.stringify(links).includes('unrelated'))
})

test('an unavailable runtime keeps declarations and a denied or unrelated Workload cannot supply them', async () => {
  const offline = await explore({ tree: { state: 'unavailable' } })
  assert.deepEqual(offline.links, [])
  assert.equal(offline.data.workload?.endpoints.length, 1)
  assert.equal(offline.data.sources.tree?.state, 'unavailable')
  const foreign = { ...workload, spec: { ...workload.spec, owner: { ...workload.spec.owner, componentName: 'other' } } }
  for (const source of [ready(foreign), { state: 'denied' } as const]) {
    const { data, links } = await explore({ workload: source })
    assert.equal(data.workload, undefined)
    assert.equal(links.length, 2)
  }
})

test('a backend mismatch or cross-namespace reference is visible without inventing a link', async () => {
  const wrong = route([
    { name: 'other' }, { name: scope.component, port: 9090 },
    { name: scope.component, namespace: 'other' }, { name: scope.component, port: 9090 },
  ])
  const { links } = await explore({ tree: ready(tree([wrong, service])) })
  assert.equal(links.length, 3)
  assert.match(links[0].difference ?? '', /expects Service osp-smoke-api/)
  assert.equal(links[0].resource, undefined)
  assert.match(links[1].difference ?? '', /declares port 8080/)
  assert.equal(links[1].resource?.name, scope.component)
  assert.match(links[2].difference ?? '', /different runtime namespace/)
  assert.equal(links[2].resource, undefined)
})

test('a shared endpoint label, empty rule or non-Service backend never creates an edge', async () => {
  const unrelated = node('Service', 'other', { metadata: { labels: routeLabels } })
  const withoutRefs = route([{ name: 'other', kind: 'Bucket' }, { name: 'other', group: 'custom' }])
  assert.deepEqual((await explore({ tree: ready(tree([unrelated, withoutRefs])) })).links, [])
  const duplicate = { ...service, uid: 'another' }
  const { links } = await explore({ tree: ready(tree([route([{ name: scope.component }]), service, duplicate])) })
  assert.equal(links[0].resource, undefined)
})

test('an empty Service event batch differs from no Service batch or warnings predating the binding', async () => {
  const events = [
    { ...service, events: [
      { type: 'Warning', reason: 'Failed', lastTimestamp: '2026-12-10T12:00:00Z' },
      { type: 'Warning', reason: 'Failed' },
    ] },
  ]
  const old = await explore({ events: ready(events) })
  assert.ok(old.data.eventCoverage?.has(service.uid))
  assert.deepEqual(old.data.warnings, [])
  const empty = await explore({ events: ready([{ ...service, events: [] }]) })
  assert.ok(empty.data.eventCoverage?.has(service.uid))
  const missing = await explore({ events: ready([]) })
  assert.equal(missing.data.eventCoverage?.has(service.uid), false)
})

test('declarations and references can arrive in either order without obscuring the responding source', async () => {
  for (const slow of ['tree', 'workload'] as const) {
    const { host } = reader(responses({ workload: ready(workload), tree: ready(architectureTree()) }))
    const read = host.read
    host.read = async (source, context, signal) => {
      if (source === slow) await new Promise(resolve => setTimeout(resolve, 20))
      return read(source, context, signal)
    }
    let progressSeen = false
    const result = await investigate({ context: scope, host, view: 'architecture' },
      new AbortController().signal, 1000, partial => {
        if (!partial.pending?.includes(slow) || partial.pending.includes('workload') && partial.pending.includes('tree')) return
        progressSeen = true
        if (slow === 'tree') assert.equal(partial.workload?.endpoints[0].name, 'http')
        else assert.equal(relationships(partial, scope).length, 2)
      })
    assert.ok(progressSeen)
    assert.ok(result?.workload)
    assert.equal(relationships(result, scope).length, 2)
  }
})
