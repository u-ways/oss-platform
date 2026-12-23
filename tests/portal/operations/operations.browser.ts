import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Locator, Page } from 'playwright-core'
import type { PortalContext, PortalSource } from '../../../platform/portal/contract'
import { bundle, withBrowser, withPortal } from '../browser'
import { architectureTree, owned, workload } from './architecture'
import {
  binding, development, developmentTree, eventFor, failingPod, marker, observedAt, ready, ref,
  releaseName, responses, scope, tree,
} from './fixtures'
import type { Responses } from './fixtures'
import {
  abortTree, analysisRun, candidate, parked, pausedTree, replicaSet, rolloutNode, stable,
} from './production'

function rows(overrides: Responses, context = scope) {
  const results = responses(overrides, context.environment)
  return (Object.keys(results) as PortalSource[]).map(source => ({
    scope: context, source, result: results[source]!,
  }))
}

function path(view: string, context: PortalContext) {
  return '/portal/' + view + '/' + context.namespace + '/' + context.project + '/' + context.component +
    '?env=' + context.environment + '&timeRange=10m'
}

async function tabTo(page: Page, target: Locator) {
  await target.waitFor()
  for (let step = 0; step < 40; step++) {
    if (await target.evaluate(element => element === document.activeElement)) return
    await page.keyboard.press('Tab')
  }
  assert.fail('Control not reachable by Tab')
}

async function contained(page: Page) {
  const fits = await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth)
  assert.ok(fits, 'The page must fit the viewport')
  assert.ok(!(await page.content()).includes(marker), 'A private source field escaped into the document')
}

function failingTree() {
  const parent = ref('ReplicaSet', 'api-' + candidate)
  return tree([
    parked, rolloutNode(), replicaSet(stable, 3, 3), replicaSet(candidate, 1, 0),
    failingPod('candidate-pod', 'ImagePullBackOff', parent),
  ])
}

test('a production failure has scoped evidence links and a keyboard-accessible route back', async () => {
  await withPortal(async ({ page, mount }) => {
    const requests: string[] = []
    page.on('request', request => requests.push(request.method()))
    const links = {
      service: path('service', scope), logs: path('logs', scope),
      events: path('events', scope), metrics: path('metrics', scope),
    }
    await mount({
      context: scope, view: 'diagnostics', width: 320, theme: 'dark', links,
      rows: rows({
        metrics: ready({
          cpuUsage: { cpuUsage: [{ timestamp: observedAt, value: 0.0125 }] },
          memoryUsage: { memoryUsage: [{ timestamp: '2026-12-10T13:11:45Z', value: 3 * 1024 ** 2 }] },
        }),
        tree: ready(failingTree()), events: ready([
          eventFor('candidate-pod', 'ImagePullBackOff', '04', 3),
          eventFor('candidate-pod', 'ImagePullBackOff', '05', 2),
        ]),
      }),
    })
    await page.getByText('5 warnings', { exact: false }).first().waitFor()
    await page.getByText('CPU · 12.5 mCPU').waitFor()
    const text = await page.locator('body').innerText()
    assert.match(text, /Memory · 3 MiB/)
    assert.match(text, /13:11:45 UTC/)
    assert.match(text, /13:12:00 UTC/)
    assert.match(text, /published image tag and package visibility/)
    assert.match(text, /last 10 minutes/)
    assert.equal(text.match(/ImagePullBackOff/g)?.length, 1)
    const back = page.getByRole('link', { name: releaseName })
    await tabTo(page, back)
    assert.equal(await back.getAttribute('href'), links.service)
    for (const name of ['events', 'logs', 'metrics'] as const) {
      assert.equal(await page.getByRole('link', { name: 'Open ' + name }).getAttribute('href'), links[name])
    }
    assert.deepEqual(requests, [])
    await contained(page)
  })
})

test('a paused rollout, missing requests, recovery and a development switch stay read-only', async () => {
  await withPortal(async ({ page, mount }) => {
    await mount({
      context: scope, view: 'canary', width: 320,
      rows: rows({ tree: ready(pausedTree()), analysis: ready(analysisRun()), requests: { state: 'unavailable' } }),
    })
    await page.getByText(/A score of 1/).waitFor()
    const text = await page.locator('body').innerText()
    assert.match(text, /Waiting for promotion/)
    assert.match(text, /3 ready/)
    assert.match(text, /1 ready/)
    assert.match(text, /25% candidate/)
    assert.match(text, /Traffic share unknown/)
    assert.match(text, /parked at zero/)
    assert.equal(await page.getByRole('link', { name: releaseName }).count(), 0)
    assert.equal(await page.getByRole('button', { name: /promote|abort|rollback|deploy/i }).count(), 0)
    await contained(page)
    await mount({ context: scope, view: 'canary', rows: rows({ tree: ready(abortTree()) }) })
    await page.getByText(/Stable replicas restored/).waitFor()
    assert.match(await page.locator('body').innerText(), /Degraded/)
    assert.match(await page.locator('body').innerText(), /unchanged since the abort/)
    await mount({
      context: development, view: 'canary',
      rows: rows({ tree: ready(developmentTree([])) }, development),
    })
    await page.getByText(/1 of 1 ready/).waitFor()
    assert.doesNotMatch(await page.locator('body').innerText(), /Rollout|Degraded|candidate|Stable replicas/)
  })
})

test('keyboard follows a declared endpoint to verified Service diagnostics and back', async () => {
  await withPortal(async ({ page, mount }) => {
    const links = { diagnostics: path('diagnostics', scope), events: path('events', scope) }
    await mount({
      context: scope, view: 'architecture', width: 320, theme: 'dark', links,
      rows: rows({ component: ready(owned), workload: ready(workload), tree: ready(architectureTree()) }),
    })
    const endpoint = page.locator('summary').filter({ hasText: 'http · HTTP port 8080' })
    await tabTo(page, endpoint)
    await page.keyboard.press('Enter')
    await page.getByText(/spec.endpoints.http/).waitFor()
    await tabTo(page, page.getByRole('link', { name: 'Follow HTTPRoute api-http' }))
    await page.keyboard.press('Enter')
    const backend = page.locator('summary').filter({ hasText: 'HTTPRoute api-http' })
    assert.ok(await backend.evaluate(element => element === document.activeElement))
    await page.keyboard.press('Enter')
    await page.getByText('spec.rules[].backendRefs').waitFor()
    const inspect = page.getByRole('button', { name: 'Inspect Service osp-smoke-api' })
    await tabTo(page, inspect)
    await page.keyboard.press('Enter')
    const panel = page.getByRole('region', { name: 'Service osp-smoke-api diagnostics' })
    await panel.waitFor()
    assert.ok(await panel.evaluate(element => element === document.activeElement))
    assert.equal(await panel.getByRole('link', { name: 'Open service diagnostics' }).getAttribute('href'), links.diagnostics)
    assert.equal(await panel.getByRole('link', { name: 'Open events' }).getAttribute('href'), links.events)
    assert.doesNotMatch(await page.locator('body').innerText(), /unrelated/)
    await contained(page)
    await page.keyboard.press('Escape')
    assert.ok(await inspect.evaluate(element => element === document.activeElement))
  })
})

test('a delayed response cannot reappear after an account change and access denial', async () => {
  await withPortal(async ({ page, mount }) => {
    const delayed = rows({ tree: ready(failingTree()) }).map(row =>
      row.source === 'tree' ? { ...row, delayMs: 180 } : row)
    await mount({ context: scope, view: 'diagnostics', rows: delayed })
    await page.getByText(/Checking evidence/).waitFor()
    await mount({ context: scope, view: 'diagnostics', rows: rows({ component: { state: 'denied' } }) })
    await page.getByRole('status').getByText(/Access denied/).waitFor()
    await page.waitForTimeout(250)
    assert.doesNotMatch(await page.locator('body').innerText(), /candidate-pod|ImagePullBackOff|osp-smoke-api-test-release/)
    const retry = page.getByRole('button', { name: 'Retry this selection' })
    await tabTo(page, retry)
    await page.keyboard.press('Enter')
    await page.getByRole('status').getByText(/Access denied/).waitFor()
    await page.locator('.osp-operations:focus').waitFor()
    await tabTo(page, retry)
    await contained(page)
  })
})

test('missing, ambiguous and conflicting runtime evidence is distinct from a workload failure', async () => {
  await withPortal(async ({ page, mount }) => {
    await mount({ view: 'canary', context: scope, rows: rows({
      tree: ready(tree([parked, rolloutNode(), { ...rolloutNode(), uid: 'another' }])),
    }) })
    await page.getByRole('heading', { name: 'Rollout health unknown' }).waitFor()
    assert.ok((await page.locator('body').innerText()).includes(releaseName))
    await mount({ view: 'architecture', context: scope, rows: rows({
      workload: ready(workload), tree: { state: 'unavailable' },
    }) })
    await page.getByText('http · HTTP port 8080').waitFor()
    await page.getByText(/No runtime references could be verified/).waitFor()
    assert.equal(await page.getByRole('button', { name: /^Inspect/ }).count(), 0)
    await mount({ view: 'diagnostics', context: { ...scope, environment: '' }, rows: rows({ tree: ready(failingTree()) }) })
    await page.getByText(/Choose a service, project and environment/).waitFor()
    assert.doesNotMatch(await page.locator('body').innerText(), /candidate-pod|ImagePullBackOff/)
  })
})

test('the release stub and registered view preserve all four filters with only scoped reads', async () => {
  await withBrowser(async page => {
    const visits: string[] = []
    page.on('request', request => visits.push(request.method() + ' ' + request.url()))
    await page.addInitScript({ content: await bundle('operations/journey.js') })
    const url = (view: string) => 'https://portal.test/' + view + '?' + new URLSearchParams(scope)
    await page.goto(url('service'))
    await tabTo(page, page.getByRole('link', { name: 'Investigate this release' }))
    await Promise.all([page.waitForURL(url('diagnostics')), page.keyboard.press('Enter')])
    const back = page.getByRole('link', { name: releaseName })
    await tabTo(page, back)
    assert.deepEqual(await page.evaluate(() => window.operationReads),
      ['component', 'binding', 'metrics', 'tree', 'events'].map(source => ({ source, selection: scope })))
    await Promise.all([page.waitForURL(url('service')), page.keyboard.press('Enter')])
    await page.getByRole('link', { name: 'Investigate this release' }).waitFor()
    for (const view of ['canary', 'architecture']) {
      await page.goto(url(view))
      await page.getByText('Sources and observation times').waitFor()
      const expected = view === 'canary' ? ['component', 'binding', 'tree', 'analysis'] :
        ['component', 'binding', 'workload', 'tree', 'events']
      assert.deepEqual(await page.evaluate(() => window.operationReads),
        expected.map(source => ({ source, selection: scope })))
    }
    assert.deepEqual(visits, ['service', 'diagnostics', 'service', 'canary', 'architecture'].map(view => 'GET ' + url(view)))
  })
})

test('a visible release clears immediately while a replacement account is still resolving', async () => {
  await withPortal(async ({ page, mount }) => {
    await mount({
      view: 'diagnostics', context: scope, rows: rows({ tree: ready(failingTree()) }),
      links: { service: path('service', scope) },
    })
    await page.getByText('ImagePullBackOff').waitFor()
    const denied = rows({ component: { state: 'denied' } }).map(row =>
      row.source === 'component' ? { ...row, delayMs: 150 } : row)
    await mount({ view: 'diagnostics', context: scope, rows: denied })
    const during = await page.locator('main').innerText()
    assert.doesNotMatch(during, /ImagePullBackOff|candidate-pod|osp-smoke-api-test-release/)
    assert.equal(await page.getByRole('link', { name: releaseName }).count(), 0)
    await page.getByRole('heading', { name: 'Check your access' }).waitFor()
    assert.doesNotMatch(await page.locator('body').innerText(), /ImagePullBackOff|candidate-pod/)
  })
})

test('the policy guide is reachable by keyboard while the tree loads, without disclosing the source message', async () => {
  await withPortal(async ({ page, mount }) => {
    const denied = binding()
    Object.assign(denied.status.conditions[0], { reason: 'AdmissionDenied', constraint: 'enforce-code-coverage-simple' })
    await mount({
      view: 'diagnostics', context: scope, width: 320,
      rows: rows({ binding: ready(denied), tree: ready(failingTree()) }).map(row =>
        row.source === 'tree' ? { ...row, delayMs: 3000 } : row),
    })
    await page.getByText('Checking Resource tree…').waitFor()
    assert.ok(await page.getByRole('heading', { name: 'Admission blocked this release' }).isVisible())
    await tabTo(page, page.getByRole('link', { name: 'How to resolve the denial' }))
    await page.keyboard.press('Enter')
    assert.ok(await page.locator('#osp-admission-guide').evaluate(node => node === document.activeElement))
    assert.match(await page.locator('main').innerText(), /full commit SHA/)
    await contained(page)
  })
})
