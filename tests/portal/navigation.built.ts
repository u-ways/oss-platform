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
