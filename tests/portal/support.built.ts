import { test } from 'node:test'
import assert from 'node:assert/strict'
import { withBrowser } from './browser'
import { compiledPortal } from './built'

test('Create retains the native import form and its Support entry for the paired companion', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page)
    state.session = true
    await page.goto('https://portal.test/create')
    await page.getByText('Import to Catalog', { exact: true }).first().click()
    await page.getByText('Register an existing catalog entity', { exact: false }).first().waitFor()
    assert.equal(new URL(page.url()).pathname, '/catalog-import')
    await page.locator('[data-testid="support-button"]').click()
    const support = page.locator('[data-testid="support-button-popover"]')
    assert.equal(await support.locator('a[href="http://127.0.0.1:8765/"]').count(), 1)
    await page.goto('https://portal.test/teams')
    assert.equal(await page.getByRole('link', { name: 'Manage teams' }).getAttribute('href'), 'http://127.0.0.1:8765/')
  })
})
