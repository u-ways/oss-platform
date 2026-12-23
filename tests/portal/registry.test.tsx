import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import type { PortalProps } from '../../platform/portal/contract'
import { register } from '../../platform/portal/registry'
import { fixtureHost, type FixtureRow } from './fixture'

const scope = { namespace: 'team-blue', project: 'blue', component: 'orders', environment: 'staging' }
const row: FixtureRow = {
  source: 'component', scope, result: { state: 'ready', data: { name: 'orders' }, observedAt: '2026-04-01T10:00:00Z' },
}

test('optional modules have distinct views and can render independently', () => {
  const service = ({ context }: PortalProps) => <p>{context.component}</p>
  const diagnostics = ({ context }: PortalProps) => <p>{context.environment}</p>
  const host = fixtureHost([])
  const services = register(service)
  const operations = register(undefined, diagnostics)
  assert.deepEqual(register(), {})
  assert.deepEqual(Object.keys(services), ['service', 'compare', 'api', 'history'])
  assert.deepEqual(Object.keys(operations), ['diagnostics', 'canary', 'architecture'])
  assert.deepEqual(register(service, diagnostics), { ...services, ...operations })
  const Overview = services.service!
  const Investigate = operations.diagnostics!
  assert.equal(renderToStaticMarkup(<Overview context={scope} view="service" host={host} />), '<p>orders</p>')
  assert.equal(renderToStaticMarkup(<Investigate context={scope} view="diagnostics" host={host} />), '<p>staging</p>')
})

test('fixture reads require the exact source, scope and a unique result', async () => {
  const host = fixtureHost([row])
  const { signal } = new AbortController()
  assert.deepEqual(await host.read('component', scope, signal), row.result)
  for (const key of Object.keys(scope)) {
    assert.deepEqual(await host.read('component', { ...scope, [key]: 'other' }, signal), { state: 'unavailable' })
  }
  assert.deepEqual(await host.read('history', scope, signal), { state: 'unavailable' })
  assert.deepEqual(await fixtureHost([row, row]).read('component', scope, signal), { state: 'unavailable' })
  assert.equal(host.href('diagnostics', scope), undefined)
})

test('aborted fixture requests never deliver a response', async () => {
  const host = fixtureHost([{ ...row, delayMs: 1000 }])
  const controller = new AbortController()
  const pending = host.read('component', scope, controller.signal)
  controller.abort()
  await assert.rejects(pending, { name: 'AbortError' })
  await assert.rejects(host.read('component', scope, controller.signal), { name: 'AbortError' })
})
