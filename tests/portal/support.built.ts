import { test } from 'node:test'
import assert from 'node:assert/strict'
import { withBrowser } from './browser'
import { compiledPortal } from './built'
import { registry } from '../../platform/portal/available'

for (const variant of ['stock', 'dist'] as const) {
  const portal = variant === 'stock' ? 'stock' : 'enhanced'
  test(`${portal} opens the pinned namespace template without submitting a task`, async () => {
    await withBrowser(async page => {
      const state = await compiledPortal(page, variant)
      state.session = true
      let writes = 0
      page.on('request', request => {
        if (request.method() !== 'GET' && new URL(request.url()).pathname.startsWith('/api/scaffolder/')) writes++
      })
      await page.goto('https://portal.test/create/templates/default/create-openchoreo-namespace')
      await page.getByText('Namespace Details', { exact: true }).first().waitFor()
      await page.getByRole('textbox', { name: /Display Name/ }).waitFor()
      assert.ok(state.schemaReads)
      assert.equal(writes, 0)
    })
  })

  test(`${portal} still resolves the native release bookmark for a bound environment`, async () => {
    await withBrowser(async page => {
      const state = await compiledPortal(page, variant)
      state.session = true
      state.deployed = true
      const target = 'https://portal.test/catalog/team-payments/component/osp-smoke-api/environments/release/staging'
      if (variant === 'dist' && !registry.service) {
        await page.goto('https://portal.test/')
        const deployment = page.getByRole('listitem').filter({ hasText: 'payments · Updated' })
        await deployment.getByRole('link', { name: 'osp-smoke-api · staging' }).click()
        await page.waitForURL(target)
        await page.reload()
      } else {
        await page.goto(target)
      }
      await page.getByText('Release Details', { exact: true }).first().waitFor()
      await page.getByText('Staging', { exact: true }).first().waitFor()
      assert.equal(page.url(), target)
    })
  })

  test(`${portal} Create retains the native import form and paired Teams Support entry`, async () => {
    await withBrowser(async page => {
      const state = await compiledPortal(page, variant)
      state.session = true
      await page.goto('https://portal.test/create')
      await page.getByText('Import to Catalog', { exact: true }).first().click()
      await page.getByText('Register an existing catalog entity', { exact: false }).first().waitFor()
      assert.equal(new URL(page.url()).pathname, '/catalog-import')
      await page.locator('[data-testid="support-button"]').click()
      const support = page.locator('[data-testid="support-button-popover"]')
      assert.equal(await support.locator('a[href="http://127.0.0.1:8765/"]').count(), 1)
      if (variant === 'dist') {
        await page.goto('https://portal.test/teams')
        assert.equal(await page.getByRole('link', { name: 'Manage teams' }).getAttribute('href'), 'http://127.0.0.1:8765/')
      }
    })
  })

  test(`${portal} preserves sign-in, API bookmarks, Try Out and both catalogue indexes`, async () => {
    await withBrowser(async page => {
      const state = await compiledPortal(page, variant)
      const apiName = 'payments-osp-smoke-api-http'
      const api = 'https://portal.test/catalog/team-payments/api/' + apiName
      const definition = api + '/definition'
      await page.goto(definition)
      const signIn = page.getByRole('button', { name: /sign in/i }).first()
      await signIn.waitFor()
      assert.equal(state.authenticatedCatalogueReads, 0)
      await signIn.click()
      if (variant === 'stock') await page.getByText('API Definition: ' + apiName, { exact: true }).waitFor()
      else await page.getByRole('heading', { name: 'OpenAPI definition' }).waitFor()
      assert.deepEqual(state.redirects, [definition])
      assert.equal(page.url(), definition)
      await page.goto(api + '/try-out')
      if (variant === 'stock') await page.getByText('No deployments available', { exact: true }).waitFor()
      else await page.getByText(/Try Out needs a verified public development endpoint/).waitFor()
      assert.equal(page.url(), api + '/try-out')
      for (const [path, name] of [['/catalog', 'Catalog'], ['/api-docs', 'APIs']]) {
        await page.goto('https://portal.test' + path)
        await page.getByRole('heading', { name, exact: true }).first().waitFor()
        assert.equal(new URL(page.url()).pathname, path)
      }
      await page.goto('https://portal.test/catalog/default/group/team-payments')
      await page.getByText('team-payments', { exact: true }).first().waitFor()
      assert.equal(await page.locator('nav[aria-label="sidebar nav"] a[aria-label="Teams"]').count(), variant === 'stock' ? 0 : 1)
      assert.equal(state.redirects.length, 1)
    })
  })
}
