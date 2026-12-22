import { test } from 'node:test'
import assert from 'node:assert/strict'
import { capture, withBrowser } from './browser'
import { compiledPortal } from './built'
import { workPath } from '../../platform/portal/routes'
import { scope } from './example'

test('the compiled portal keeps sign-in and the authenticated service route', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page)
    const work = 'https://portal.test' + workPath('service', scope)
    await page.goto(work)
    await page.getByRole('button', { name: /sign in/i }).first().waitFor()
    assert.equal(state.authenticatedCatalogueReads, 0)
    state.session = true
    await page.goto(work)
    await page.getByRole('heading', { name: scope.component, exact: true }).waitFor()
    assert.ok(state.authenticatedCatalogueReads >= 2)
    await page.getByRole('link', { name: 'Catalogue entry' }).waitFor()
  })
})

test('the native Home extension preserves other favourites and omits the global visit listener', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page)
    state.session = true
    state.stars = ['template:default/other']
    await page.goto('https://portal.test/')
    await page.getByRole('heading', { name: 'Developer home' }).waitFor()
    await page.getByRole('link', { name: 'Open Payments team' }).waitFor()
    const row = page.getByRole('listitem').filter({ hasText: 'payments · Updated' })
    await row.getByRole('button', { name: /Add .* to favourites/ }).click()
    const favourites = page.getByRole('region', { name: 'Favourites' })
    await favourites.getByRole('link', { name: scope.component }).waitFor()
    await capture(page, 'home')
    assert.deepEqual(state.stars, ['template:default/other', 'component:team-payments/osp-smoke-api'])
    await page.reload()
    await favourites.getByRole('button', { name: /Remove .* from favourites/ }).click()
    await favourites.getByText(/Star a service/).waitFor()
    assert.deepEqual(state.stars, ['template:default/other'])
    const visits = await page.evaluate(() => Object.keys(localStorage).filter(key => key.includes('visited') || key.includes('visits')))
    assert.deepEqual(visits, [])
  })
})

test('the stock API owner link and Teams navigation reach the same Group overview', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page)
    state.session = true
    const group = '/catalog/default/group/team-payments'
    const api = '/catalog/team-payments/api/payments-osp-smoke-api-http'
    await page.goto('https://portal.test' + api)
    const owner = page.locator(`a[href="${group}"]`).first()
    await owner.waitFor()
    await owner.click()
    const overview = page.getByRole('region', { name: 'What this team owns' })
    await overview.getByRole('link', { name: scope.component, exact: true }).waitFor()
    assert.equal(new URL(page.url()).pathname, group)
    assert.equal(await overview.getByRole('link', { name: 'Payments' }).getAttribute('href'),
      '/catalog/team-payments/system/payments')
    assert.equal(await overview.locator(`a[href="${api}"]`).count(), 1)
    assert.equal(await page.getByRole('link', { name: 'Manage teams' }).getAttribute('href'), 'http://127.0.0.1:8765/')
    await capture(page, 'team')
    const teams = page.locator('nav[aria-label="sidebar nav"] a[aria-label="Teams"]')
    assert.equal(await teams.count(), 1)
    await teams.click()
    await page.getByRole('searchbox', { name: 'Search teams' }).fill('payments')
    await page.getByRole('link', { name: 'Payments', exact: true }).click()
    await overview.getByRole('link', { name: scope.component, exact: true }).waitFor()
    assert.equal(new URL(page.url()).pathname, group)
    await overview.locator(`a[href="${api}"]`).click()
    await owner.waitFor()
    assert.equal(new URL(page.url()).pathname, api)
  })
})

test('guided setup opens from a native Group without sending a proposed app name', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page)
    state.session = true
    const proposed = 'orders-api'
    const sent: string[] = []
    page.on('request', request => {
      if ((request.url() + request.postData()).includes(proposed)) sent.push(request.method())
    })
    await page.goto('https://portal.test/catalog/default/group/team-payments')
    await page.getByRole('link', { name: 'Create a service' }).click()
    await page.getByRole('textbox', { name: 'App name' }).fill(proposed)
    await page.getByText('just run-osp app create orders-api --team payments --dry-run', { exact: true }).waitFor()
    assert.equal(new URL(page.url()).search, '?team=payments')
    await capture(page, 'setup')
    await page.getByRole('textbox', { name: 'App name' }).fill('osp-smoke-api')
    await page.getByRole('link', { name: 'Open osp-smoke-api' }).waitFor()
    assert.deepEqual(sent, [])
  })
})
