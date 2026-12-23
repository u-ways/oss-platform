import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import type { PortalContext, PortalHost } from '../../../platform/portal/contract'
import { loadService, ServiceContent } from '../../../platform/portal/services'
import { fixtureHost } from '../fixture'
import { http, gateway } from './api-data'
import { context, fixtures, links, otherTeam, ready, rows, serviceRows } from './data'

function journey(scope: PortalContext) {
  const repo = `example/${scope.project}-ledger`
  const { release } = fixtures(scope, repo)
  const endpoints = { http: http() }
  const observed = { ...gateway, host: gateway.host.replace(context.namespace, scope.namespace) }
  return [
    ...serviceRows(scope, {
      release: ready({ ...release, spec: {
        ...release.spec, workload: { ...release.spec.workload, endpoints },
      } }),
      route: ready([observed]),
      workload: ready({ metadata: { namespace: scope.namespace }, spec: { owner: release.spec.owner, endpoints } }),
      history: ready([]),
    }, repo),
    ...rows({ ...scope, environment: 'staging' }, { binding: { state: 'empty' } }),
    ...rows({ ...scope, environment: 'production' }, { binding: { state: 'denied' } }),
  ]
}

const views = ['service', 'compare', 'api', 'history'] as const

test('same service name in two teams keeps the full selection across all service journeys', async () => {
  const base = fixtureHost([...journey(context), ...journey(otherTeam)], links)
  for (const [selected, excluded] of [[context, otherTeam], [otherTeam, context]] as const) {
    for (const view of views) {
      const reads: PortalContext[] = []
      const host: PortalHost = {
        ...base,
        read(source, scope, signal) {
          reads.push(scope)
          return base.read(source, scope, signal)
        },
      }
      const page = await loadService({ host, context: selected, view }, new AbortController().signal)
      assert.equal(page.view, view)
      assert.deepEqual(reads[0], selected)
      for (const scope of reads) {
        assert.deepEqual(scope, { ...selected, environment: view === 'compare' ? scope.environment : selected.environment })
      }
      const html = renderToStaticMarkup(<ServiceContent page={page} host={host} />)
      assert.ok(!html.includes(excluded.namespace))
      assert.ok(!html.includes(`example/${excluded.project}-ledger`))
      const localLinks = Array.from(html.matchAll(/href="(\/[^"]+)"/g), match => match[1])
      assert.ok(localLinks.length)
      for (const href of localLinks) {
        assert.ok(href?.startsWith(`/${selected.namespace}/${selected.project}/${selected.component}/${selected.environment}/`))
      }
      if (view === 'api') assert.ok(html.includes(`development-${selected.namespace}.`))
      if (view === 'history' || view === 'service') assert.ok(html.includes(`example/${selected.project}-ledger`))
    }
  }
})

test('a denied account sees no data or destinations on any service view', async () => {
  const host = fixtureHost(serviceRows(context, { component: { state: 'denied' } }), links)
  for (const view of views) {
    const page = await loadService({ host, context, view }, new AbortController().signal)
    const html = renderToStaticMarkup(<ServiceContent page={page} host={host} />)
    assert.match(html, /Access denied/)
    assert.doesNotMatch(html, /href=|example|curl|ledger|amber|ghcr\.io/)
  }
})

test('production retains the native API link when only the registered workload has a schema', async () => {
  const production = { ...context, environment: 'production' }
  const { release } = fixtures(production)
  const workload = { ...release.spec.workload, endpoints: { http: { type: 'HTTP' } } }
  const base = fixtureHost(serviceRows(production, {
    release: ready({ ...release, spec: { ...release.spec, workload } }),
    workload: ready({
      metadata: { name: 'ledger', namespace: production.namespace },
      spec: { owner: release.spec.owner, endpoints: { http: http() } },
    }),
  }), links)
  const requests: string[] = []
  const host: PortalHost = {
    ...base,
    read(source, scope, signal) {
      requests.push(source)
      return base.read(source, scope, signal)
    },
  }
  const page = await loadService({ host, context: production, view: 'api' }, new AbortController().signal)
  const html = renderToStaticMarkup(<ServiceContent page={page} host={host} />)
  assert.match(html, /API in production/)
  assert.match(html, /ledger-production-v1/)
  assert.match(html, /release has no OpenAPI definition/)
  assert.ok(html.includes(`href="${links('definition', production)}"`))
  assert.ok(html.includes(`href="${links('compare', production)}"`))
  assert.doesNotMatch(html, /\/health|\/greetings|curl|Bearer/)
  assert.deepEqual(requests.sort(), ['binding', 'component', 'release', 'workload'])
})
