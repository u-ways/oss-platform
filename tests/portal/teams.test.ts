import { test } from 'node:test'
import assert from 'node:assert/strict'
import { entry, listing, managedGroup, providedBy } from '../../platform/portal/catalogue'
import { teamProject } from '../../platform/portal/teams'
import { directory, exampleEntities, partner, scope } from './example'

test('managed teams use only the exact default Group and visible project metadata', () => {
  const { group } = exampleEntities()
  const team = entry({ ...group, spec: { ...group.spec, members: ['PRIVATE_MARKER'] } }, 'group')!
  const current = directory(scope, partner)
  assert.doesNotMatch(JSON.stringify(team), /PRIVATE_MARKER/)
  assert.equal(teamProject(current, team)?.description, 'Services for payments.')
  assert.equal(teamProject(directory(partner), team), undefined)
  for (const metadata of [{ name: 'users' }, { name: 'team-x' }, { name: 'team-payments', namespace: 'other' },
    { name: 'team-a--b' }, { name: 'team-Payments' }]) {
    assert.equal(managedGroup({ ...group, metadata }), false)
  }
  assert.equal(managedGroup({ ...group, spec: { type: 'organisation' } }), false)
})

test('catalogue relations cannot mix providers between projects or namespaces', () => {
  const { component, api } = exampleEntities()
  const service = entry(component, 'component')!
  const value = entry(api, 'api')!
  assert.equal(providedBy({ ...value, providers: [] }, service), true)
  for (const changed of [{ namespace: partner.namespace }, { project: partner.project },
    { providers: ['component:team-delivery/osp-smoke-api'] }]) {
    assert.equal(providedBy({ ...value, ...changed }, service), false)
  }
})

test('identical rows collapse and inconsistent or malformed managed rows cannot imply an empty team', async () => {
  const signal = new AbortController().signal
  const { component } = exampleEntities()
  const result = (items: unknown[]) => listing(async () => ({ items, pageInfo: {} }), 'component', signal)
  const valid = await result([component, component])
  assert.ok('data' in valid)
  assert.equal(valid.data.length, 1)
  assert.deepEqual(await result([component, { ...component, metadata: { ...component.metadata, title: 'conflict' } }]),
    { state: 'unavailable' })
  assert.deepEqual(await result([{ ...component, spec: { system: 'system:team-delivery/payments' } }]), { state: 'unavailable' })
  assert.deepEqual(await result([{ ...component, metadata: { ...component.metadata,
    annotations: { 'openchoreo.io/deletion-timestamp': '2026-03-20T08:40:00Z' } } }]), { state: 'empty' })
})
