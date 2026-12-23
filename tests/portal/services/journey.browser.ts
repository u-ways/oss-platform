import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { PortalView } from '../../../platform/portal/contract'
import { withPortal } from '../browser'
import { gateway, http } from './api-data'
import { context, fixtures, otherTeam, ready, serviceRows } from './data'

test('two teams traverse the service views on narrow and wide screens in both themes', async () => {
  await withPortal(async ({ page, mount }) => {
    // The standalone harness mounts the registry without Backstage's router.
    // Capture keyboard navigation locally, then mount the destination below.
    await page.evaluate(() => {
      document.addEventListener('click', event => {
        const link = event.target instanceof Element ? event.target.closest('a') : undefined
        if (link?.origin !== location.origin || link.pathname !== '/work') return
        event.preventDefault()
        history.pushState(null, '', link.href)
      })
    })
    for (const [scope, previous, theme, width] of [
      [context, otherTeam, 'light', 960], [otherTeam, context, 'dark', 320],
    ] as const) {
      const repo = `example/${scope.project}-ledger`
      const { release } = fixtures(scope, repo)
      const workload = { ...release.spec.workload, endpoints: { http: http() } }
      const rows = serviceRows(scope, {
        release: ready({ ...release, spec: { ...release.spec, workload } }),
        route: ready([{ ...gateway, host: gateway.host.replace(context.namespace, scope.namespace) }]),
        history: ready([]),
      }, repo)
      const work = (view: PortalView) => `/work?${new URLSearchParams({ ...scope, view })}`
      const destinations = {
        service: work('service'), compare: work('compare'), api: work('api'), history: work('history'),
        definition: `/catalog/${scope.namespace}/api/ledger-http/definition`,
        owner: `/catalog/default/group/${scope.namespace}`,
      }
      await page.evaluate(url => history.replaceState(null, '', url), destinations.service)
      for (const [view, heading, action, destination] of [
        ['service', 'Deployment in development', 'View API', destinations.api],
        ['api', 'API in development', 'Compare releases', destinations.compare],
        ['compare', 'Compare releases', 'View history', destinations.history],
        ['history', 'History in development', 'Service overview', destinations.service],
      ] as const) {
        assert.deepEqual(Object.fromEntries(new URL(page.url()).searchParams), { ...scope, view })
        await mount({ view, context: scope, rows, links: destinations, theme, width })
        const service = page.locator('.osp-services')
        await service.getByRole('heading', { name: heading, exact: true }).waitFor()
        const link = service.getByRole('link', { name: action, exact: true })
        assert.equal(await link.getAttribute('href'), destination)
        assert.ok(!(await service.innerText()).includes(previous.namespace))
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), true)
        assert.equal(await service.locator('a:not([href]),a[href=""]').count(), 0)
        await link.press('Enter')
        assert.equal(page.url(), new URL(destination, 'https://portal.test').href)
      }
    }
  })
})

test('refreshing production history keeps event links scoped and unknown actions unattributed', async () => {
  await withPortal(async ({ page, mount }) => {
    const production = { ...context, environment: 'production' }
    const { release } = fixtures(production)
    const recorded = { environment: production.environment, release: release.metadata.name }
    const rows = serviceRows(production, {
      builds: { state: 'unavailable' },
      history: ready([
        { kind: 'snapshot', release: recorded.release, at: '2026-02-01T10:10:00Z' },
        { ...recorded, kind: 'binding', at: '2026-02-01T11:00:00Z' },
        { ...recorded, kind: 'readiness', at: '2026-02-01T11:02:00Z', outcome: 'not_ready' },
        { ...recorded, kind: 'rollback', at: '2026-02-01T11:10:00Z', actor: 'rollout-controller',
          automatic: true, outcome: 'recovered' },
      ]),
    }).map(row => ({ ...row, delayMs: row.source === 'history' ? 250 : 0 }))
    const events = `/catalog/${production.namespace}/component/ledger/runtime-events?env=production&timeRange=10m`
    await mount({ view: 'history', context: production, rows, links: { events }, theme: 'dark', width: 320 })
    const history = page.getByRole('list', { name: 'Service events, newest first' })
    const actions = history.getByRole('listitem')
    await history.waitFor()
    assert.match(await actions.nth(0).innerText(), /Automatic rollback/)
    assert.match(await actions.nth(0).innerText(), /Actor · rollout-controller/)
    assert.match(await actions.nth(1).innerText(), /Actor · Unknown/)
    assert.match(await actions.nth(1).innerText(), /Binding readiness/)
    assert.match(await actions.nth(1).innerText(), /Not ready/)
    assert.match(await actions.nth(3).innerText(), /Component snapshot/)
    assert.doesNotMatch(await actions.nth(3).innerText(), /Compare bindings/)
    const destination = history.getByRole('link', { name: 'Recent events' })
    assert.equal(await destination.getAttribute('href'), events)
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), true)

    await page.getByRole('button', { name: 'Refresh service' }).press('Enter')
    await page.getByText('Loading service…').waitFor()
    assert.equal(await page.locator('.osp-services a').count(), 0)
    await history.waitFor()
    assert.equal(await destination.getAttribute('href'), events)
    assert.equal(await actions.count(), 5)
  })
})
