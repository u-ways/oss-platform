import { test } from 'node:test'
import assert from 'node:assert/strict'
import { withBrowser } from './browser'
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
