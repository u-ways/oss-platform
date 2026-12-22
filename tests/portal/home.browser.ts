import assert from 'node:assert/strict'
import { test } from 'node:test'
import { workPath } from '../../platform/portal/routes'
import { withBrowser } from './browser'
import { start } from './siteDriver'
import { scope } from './example'

const component = 'component:team-payments/osp-smoke-api'
const service = workPath('service', scope)

test('on a first visit Home offers visible projects, a first service and two clear actions', async () => {
  await withBrowser(async page => {
    await start(page, '/', { omit: 'release-bindings' })
    await page.getByText('No deployments to show in accessible environments.', { exact: false }).waitFor()
    assert.equal(await page.getByRole('link', { name: 'Find a team', exact: true }).getAttribute('href'), '/teams')
    assert.equal(await page.getByRole('link', { name: 'Create a service' }).getAttribute('href'), '/start-service')
    assert.equal(await page.getByRole('link', { name: 'Open Payments team' }).getAttribute('href'), '/catalog/default/group/team-payments')
    assert.equal(await page.getByRole('link', { name: 'Payments', exact: true }).getAttribute('href'),
      '/catalog/team-payments/system/payments')
    await page.getByRole('link', { name: 'Find your first service' }).waitFor()
    assert.doesNotMatch(await page.locator('body').innerText(), /Ready|Observed|snapshot/)
  })
})

test('a staging visit and favourite survive reload and can be cleared independently', async () => {
  await withBrowser(async page => {
    await start(page, '/')
    const row = page.getByRole('listitem').filter({ hasText: 'payments · Updated' })
    await row.getByText('Binding · Ready').waitFor()
    for (const project of ['delivery', 'payments']) {
      const button = page.getByRole('button', { name: `Add osp-smoke-api to favourites in team-${project} / ${project}` })
      await button.waitFor()
      const link = page.getByRole('listitem').filter({ has: button }).getByRole('link')
      assert.ok(await link.evaluate((node, name) =>
        document.getElementById(node.getAttribute('aria-describedby')!)?.innerText.includes(name), `team-${project}`))
    }
    await row.getByText(/Observed/).waitFor()
    const reads = await page.evaluate(() => window.requests.filter(item => item.includes('definition?')).length)
    await row.getByRole('button', { name: /Add .* to favourites/ }).click()
    const favourites = page.getByRole('region', { name: 'Favourites' })
    await favourites.getByRole('link', { name: scope.component }).waitFor()
    assert.equal(await page.evaluate(() => window.requests.filter(item => item.includes('definition?')).length), reads)
    await row.getByRole('link', { name: 'osp-smoke-api · staging' }).click()
    await page.getByText('team-payments · staging · ready').waitFor()
    assert.equal(page.url(), 'https://portal.test' + service)
    await start(page, '/')
    const recent = page.getByRole('region', { name: 'Recently visited' })
    assert.equal(await recent.getByRole('link', { name: scope.component }).getAttribute('href'), service)
    const stored = await page.evaluate(() => Object.entries(localStorage).filter(([key]) => key.startsWith('osp.')))
    assert.equal(stored.length, 1)
    assert.deepEqual(JSON.parse(stored[0][1]), { recent: [scope] })
    await favourites.getByRole('button', { name: /Remove .* from favourites/ }).click()
    await favourites.getByText('Star a service to keep it here.').waitFor()
    await recent.getByText(/staging/).waitFor()
    await recent.getByRole('button', { name: 'Clear history' }).click()
    await recent.getByRole('link', { name: 'Find your first service' }).waitFor()
    await start(page, '/')
    await favourites.getByText(/Star a service/).waitFor()
    await recent.getByRole('link', { name: 'Find your first service' }).waitFor()
    assert.equal(await page.evaluate(() => Object.keys(localStorage).filter(key => key.startsWith('osp.')).length), 0)
  })
})

test('a second account cannot restore the first caller’s preferences or delayed deployments', async () => {
  await withBrowser(async page => {
    await start(page, service)
    await page.getByText('team-payments · staging · ready').waitFor()
    await page.getByRole('button', { name: /Add .* to favourites/ }).click()
    await page.getByRole('button', { name: /Remove .* from favourites/ }).waitFor()
    await start(page, '/', { delay: 250 })
    await page.waitForFunction(() => window.requests.some(url => url.includes('team-payments')))
    await page.evaluate(() => window.changeUser('another'))
    await page.getByRole('link', { name: 'Open Delivery team' }).waitFor()
    await page.getByText('Binding · Ready').waitFor()
    await page.waitForTimeout(350)
    assert.doesNotMatch(await page.locator('#root').innerHTML(), /payments/i)
    await page.getByRole('link', { name: 'Find your first service' }).waitFor()
    await page.getByText(/Star a service/).waitFor()
  })
})

test('revoked permissions and deleted services hide stale links, even if the settings still exist', async () => {
  await withBrowser(async page => {
    await start(page, service)
    await page.getByText('team-payments · staging · ready').waitFor()
    for (const scenario of [{ deny: 'definition' }, { omit: 'component' }, { deny: 'staging' }]) {
      await start(page, '/', { ...scenario, stars: [component] })
      const favourites = page.getByRole('region', { name: 'Favourites' })
      const recent = page.getByRole('region', { name: 'Recently visited' })
      await page.getByRole('link', { name: 'Open Delivery team' }).waitFor()
      await page.waitForFunction(() => !document.body.innerText.includes('Loading'))
      assert.doesNotMatch(await recent.innerHTML(), /payments|osp-smoke-api/i)
      if (scenario.deny !== 'staging') assert.doesNotMatch(await favourites.innerHTML(), /payments|osp-smoke-api/i)
      else assert.doesNotMatch(await page.locator('#root').innerHTML(), /staging/i)
    }
  })
})

test('unavailable settings or bindings do not hide projects or claim an empty deployment list', async () => {
  await withBrowser(async page => {
    await start(page, '/', { unavailable: 'release-bindings', deny: 'multiget' })
    await page.getByText(/Access denied for favourites/).waitFor()
    await page.getByText(/Unable to load deployment details/).waitFor()
    await page.getByRole('link', { name: 'Open Payments team' }).waitFor()
    assert.doesNotMatch(await page.locator('body').innerText(), /No deployments|Binding · Ready/)
    await page.evaluate(() => { window.scenario = { saveError: true } })
    await page.getByRole('button', { name: 'Refresh' }).click()
    const row = page.getByRole('listitem').filter({ hasText: 'payments · Updated' })
    await row.getByRole('button', { name: /Add .* to favourites/ }).click()
    await page.getByRole('alert').filter({ hasText: 'Could not save' }).waitFor()
    assert.equal(await page.getByRole('button', { name: /Remove .* from favourites/ }).count(), 0)
  })
})

test('without a specialist, favourites open the component and bound deployments retain staging', async () => {
  await withBrowser(async page => {
    await start(page, '/', { modules: 'none', stars: [component] })
    const path = '/catalog/team-payments/component/osp-smoke-api'
    const favourite = page.getByRole('region', { name: 'Favourites' }).getByRole('link', { name: scope.component })
    assert.equal(await favourite.getAttribute('href'), path)
    const row = page.getByRole('listitem').filter({ hasText: 'payments · Updated' })
    assert.equal(await row.getByRole('link').getAttribute('href'), path + '/environments/release/staging')
    await page.evaluate(() => window.replaceConnection('second'))
    await page.getByRole('link', { name: 'Open Delivery team' }).waitFor()
    await page.getByText('Star a service to keep it here.').waitFor()
    assert.doesNotMatch(await page.locator('#root').innerHTML(), /payments/i)
  })
})

test('a Group listing failure does not imply empty shortcuts', async () => {
  await withBrowser(async page => {
    await start(page, '/', { unavailable: 'group', stars: [component] })
    await page.getByText(/Unable to load team links/).waitFor()
    await page.getByRole('link', { name: 'Payments', exact: true }).waitFor()
    assert.doesNotMatch(await page.locator('#root').innerText(), /Star a service|Find your first service/)
  })
})

test('a page of denied services still allows a later authorised deployment to be found', async () => {
  await withBrowser(async page => {
    await start(page, '/', { deniedServices: 12 })
    const next = page.getByRole('button', { name: 'Load more services' })
    await page.getByText(/Access denied for deployment details/).waitFor()
    assert.doesNotMatch(await page.locator('#root').innerHTML(), /denied-[0-9]/)
    await next.click()
    await page.getByRole('listitem').filter({ hasText: 'payments · Updated' }).waitFor()
    assert.equal(await next.count(), 0)
    await start(page, '/', { deniedServices: 10 })
    await page.getByRole('listitem').filter({ hasText: 'payments · Updated' }).waitFor()
    assert.equal(await next.count(), 0)
  })
})

test('a failed binding read removes restored environment links without hiding a readable component', async () => {
  await withBrowser(async page => {
    await start(page, service)
    await page.getByText('team-payments · staging · ready').waitFor()
    await start(page, '/', { stars: [component], deny: 'release-bindings' })
    await page.getByText(/Access denied for deployment details/).waitFor()
    const row = page.getByRole('region', { name: 'Favourites' }).getByRole('link', { name: scope.component })
    assert.equal(await row.getAttribute('href'), '/catalog/team-payments/component/osp-smoke-api')
    assert.doesNotMatch(await page.locator('#root').innerHTML(), /staging/i)
    await start(page, '/catalog/default/group/team-payments', { deny: 'release-bindings' })
    assert.equal(await page.getByRole('link', { name: scope.component, exact: true }).getAttribute('href'),
      '/catalog/team-payments/component/osp-smoke-api')
  })
})
