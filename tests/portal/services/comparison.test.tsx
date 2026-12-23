import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import type { PortalResult } from '../../../platform/portal/contract'
import { loadService, ServiceContent } from '../../../platform/portal/services'
import { fixtureHost } from '../fixture'
import { context, fixtures, links, observedAt, ready, rows, serviceRows } from './data'
import type { Replies } from './data'

const prod = { ...context, environment: 'production' }
const stage = { ...context, environment: 'staging' }
const development = fixtures()
const production = fixtures(prod)
const rollout = {
  metadata: {
    name: 'ledger-production', namespace: 'dp-team-amber-production',
    labels: {
      'openchoreo.dev/namespace': prod.namespace, 'openchoreo.dev/component': prod.component,
      'openchoreo.dev/project': prod.project, 'openchoreo.dev/environment': prod.environment,
    },
  },
  releaseName: production.release.metadata.name,
  spec: { workloadRef: { kind: 'Deployment', name: 'ledger-production' } },
  status: { phase: 'Healthy' },
}
const schema = { type: 'openapi', content: '{"openapi":"3.1.0","paths":{}}' }

function release(data: typeof production, definition?: typeof schema) {
  const workload = { ...data.release.spec.workload, endpoints: { http: { type: 'HTTP', schema: definition } } }
  return ready({ ...data.release, spec: { ...data.release.spec, workload } })
}

async function render(dev: Replies = {}, overrides: Replies = {}, staging: PortalResult = { state: 'empty' }) {
  const host = fixtureHost([
    ...serviceRows(context, { release: release(development, schema), ...dev }),
    ...rows(stage, { binding: staging }),
    ...serviceRows(prod, {
      release: release(production), rollout: ready(rollout),
      binding: ready({ ...production.binding, status: {
        conditions: [
          { type: 'Ready', status: 'True' },
          { type: 'ResourcesReady', status: 'True', reason: 'ReadyWithSuspendedResources' },
        ],
        deployment: { replicas: 0, readyReplicas: 0 },
      } }),
      history: ready([{ kind: 'target', at: observedAt, environment: 'production', release: 'ledger-prod-recorded' }]),
      ...overrides,
    }),
  ], links)
  const page = await loadService({ host, context, view: 'compare' }, new AbortController().signal)
  return renderToStaticMarkup(<ServiceContent host={host} page={page} />)
}

test('a definition alone can change across bound snapshots of the same build', async () => {
  const html = await render()
  assert.match(html, /ledger-development-v1/)
  assert.match(html, /ledger-production-v1/)
  assert.match(html, /Same build · image and commit unchanged/)
  assert.match(html, /http · OpenAPI definition added/)
  assert.doesNotMatch(html, /Image changed|Commit changed|shipped/)
  assert.match(html, /Production target in Git/)
  assert.match(html, /ledger-prod-recorded/)
  assert.match(html, /Differs from the binding/)
  assert.ok(html.includes(`href="${links('service', context)}"`))
  assert.ok(html.includes(`href="${links('service', prod)}"`))
})

test('compares source and image independently, without using the registered workload as a substitute', async () => {
  const spec = development.release.spec
  const differentImage = { ...spec.workload, container: { image: 'ghcr.io/example/ledger:revision-two' } }
  const changed = await render({
    release: ready({ ...development.release, spec: { ...spec, workload: differentImage } }),
    workload: ready({ spec: { ...spec, container: { image: 'REGISTERED_ONLY' } } }),
  })
  assert.match(changed, /Image changed/)
  assert.match(changed, /Commit unchanged/)
  assert.doesNotMatch(changed, /REGISTERED_ONLY|Same build/)
  const contradictory = fixtures().release
  contradictory.spec.workload.source.commit = 'de'.repeat(20)
  const conflict = await render({ release: ready(contradictory) })
  assert.match(conflict, /Image unchanged/)
  assert.match(conflict, /commit conflicts with an image tag/)
  assert.doesNotMatch(conflict, /Same build/)
})

test('a parked Deployment never determines production health, and an absent binding stays unbound', async () => {
  const html = await render()
  assert.match(html, /Unbound/)
  assert.match(html, /Healthy/)
  assert.ok(html.includes(`href="${links('canary', prod)}"`))
  assert.doesNotMatch(html, /Suspended|Not ready/)
  for (const failed of [
    { state: 'unavailable' } as const,
    { state: 'stale', data: rollout, observedAt } as const,
    ready({ ...rollout, releaseName: undefined }),
    ready({ ...rollout, metadata: { ...rollout.metadata, deletionTimestamp: observedAt } }),
    ready({ ...rollout, releaseName: 'wrong-release' }),
    ready({ ...rollout, metadata: { ...rollout.metadata, labels: {} } }),
    ready({ ...rollout, spec: { workloadRef: { kind: 'Deployment', name: 'another' } } }),
  ]) {
    const limited = await render({}, { rollout: failed })
    assert.doesNotMatch(limited, /Healthy|Suspended/)
    assert.match(limited, /Rollout health unavailable/)
    assert.match(limited, /Unknown/)
  }
})

test('a healthy Rollout cannot mask an unready production binding', async () => {
  const binding = ready({
    ...production.binding,
    metadata: { namespace: prod.namespace, name: production.binding.metadata.name },
    status: { conditions: [{ type: 'Ready', status: 'False' }] },
  })
  const compared = await render({}, { binding })
  const host = fixtureHost(serviceRows(prod, { binding, rollout: ready(rollout) }), links)
  const page = await loadService({ host, context: prod, view: 'service' }, new AbortController().signal)
  const overview = renderToStaticMarkup(<ServiceContent host={host} page={page} />)
  for (const html of [compared, overview]) {
    assert.match(html, /Rollout · Healthy/)
    assert.match(html, /Binding · Not ready/)
  }
  assert.match(overview, /Investigate/)
  assert.doesNotMatch(overview, /actions\/runs/)
})

test('the host can supply symmetric override summaries without a generation number', async () => {
  const projected = (data: typeof production, other: typeof development) => ready({
    metadata: { namespace: data.binding.metadata.namespace, name: data.binding.metadata.name },
    spec: data.binding.spec,
    status: { conditions: [{ type: 'Ready', status: 'True' }] },
    configurationChanges: {
      [other.binding.spec.environment]: { releaseName: other.release.metadata.name, settings: ['COLOUR'] },
    },
  })
  const html = await render({ binding: projected(development, production) }, { binding: projected(production, development) })
  assert.match(html, /Changed overrides · COLOUR/)
  assert.match(html, /OpenAPI definition added/)
})

test('only the permitted names of changed settings appear in HTML, never values, hashes or Secret references', async () => {
  const binding = ready({
    ...development.binding,
    spec: {
      ...development.binding.spec,
      workloadOverrides: { container: { env: [
        { key: 'COLOUR', value: 'HIDDEN_VALUE' },
        { key: 'OTHER', valueFrom: { secretKeyRef: { name: 'HIDDEN_REF' } } },
      ] } },
    },
    configurationChanges: {
      production: { releaseName: production.release.metadata.name, settings: ['COLOUR'], hash: 'HIDDEN_HASH' },
    },
  })
  const html = await render({ binding })
  assert.match(html, /Changed overrides · COLOUR/)
  assert.doesNotMatch(html, /HIDDEN_|OTHER|secretKeyRef|workloadOverrides/)
  const denied = await render({ binding }, { release: { state: 'denied' } })
  assert.doesNotMatch(denied, /COLOUR/)
  assert.match(denied, /Access denied/)
})

test('denied, stale and cross-environment replies do not imply a difference or an unbound release', async () => {
  const html = await render({
    binding: { state: 'stale', data: development.binding, observedAt },
  }, { binding: ready(development.binding), history: { state: 'unavailable' } }, { state: 'denied' })
  assert.match(html, /Access denied/)
  assert.match(html, /Last known data/)
  assert.match(html, /Unverified record/)
  assert.doesNotMatch(html, /Unbound|Same build|OpenAPI definition added|Healthy|Matches the binding/)
})

test('only an unambiguous, matching, dated Git target can be compared to the current production binding', async () => {
  const target = { kind: 'target', at: observedAt, environment: 'production', release: production.release.metadata.name }
  const earlier = { ...target, at: '2026-02-01T00:00:00Z', release: 'earlier' }
  const differentTeam = { ...target, namespace: 'team-blue', release: 'another-team' }
  const html = await render({}, { history: ready([earlier, differentTeam, target]) })
  assert.match(html, /Matches the binding/)
  assert.doesNotMatch(html, /another-team|earlier/)
  const ambiguous = await render({}, { history: ready([target, { ...target, release: 'conflicting' }]) })
  assert.match(ambiguous, /Unverified record/)
  assert.doesNotMatch(ambiguous, /Matches the binding|Differs from the binding|conflicting/)
  const stale = await render({}, { binding: ready({
    ...production.binding, status: { ...production.binding.status, observedGeneration: 1 },
  }), history: ready([target]) })
  assert.doesNotMatch(stale, /Same build|Matches the binding|Healthy/)
})
