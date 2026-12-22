import { test } from 'node:test'
import assert from 'node:assert/strict'
import { capture, fits, withBrowser } from './browser'
import { registry } from '../../platform/portal/available'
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

test('a native catalogue star preserves a service just added through the Group overview', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page)
    state.session = true
    await page.goto('https://portal.test/catalog/default/group/team-payments')
    const native = page.getByRole('button', { name: 'Add to favorites', exact: true })
    await native.waitFor()
    await page.getByRole('button', { name: 'Add osp-smoke-api to favourites' }).click()
    await page.getByRole('button', { name: 'Remove osp-smoke-api from favourites' }).waitFor()
    await native.click()
    await page.getByRole('button', { name: 'Remove from favorites', exact: true }).waitFor()
    assert.deepEqual([...state.stars].sort(), ['component:team-payments/osp-smoke-api', 'group:default/team-payments'])
    await page.getByRole('button', { name: 'Remove osp-smoke-api from favourites' }).click()
    await page.getByRole('button', { name: 'Add osp-smoke-api to favourites' }).waitFor()
    assert.deepEqual(state.stars, ['group:default/team-payments'])
  })
})

for (const theme of ['dark', 'light'] as const) {
  test(`the compiled ${theme} portal keeps actions visible and reachable at 320px`, async () => {
    await withBrowser(async page => {
      const state = await compiledPortal(page)
      state.session = true
      await page.setViewportSize({ width: 320, height: 768 })
      await page.emulateMedia({ colorScheme: theme })
      await page.goto('https://portal.test/')
      await page.getByRole('link', { name: 'Open Payments team' }).waitFor()
      assert.equal(await page.locator('.osp-portal').evaluate(node => getComputedStyle(node).colorScheme), theme)
      await capture(page, 'home-' + theme + '-320')
      await fits(page)
      const menu = page.locator('[data-testid="mobile-sidebar-root"] [aria-label="Menu"]')
      await menu.focus()
      await page.keyboard.press('Enter')
      await page.locator('a[aria-label="Teams"]:visible').first().click()
      const team = page.getByRole('link', { name: 'Payments', exact: true })
      await team.waitFor()
      await fits(page)
      await team.focus()
      await page.keyboard.press('Enter')
      const owned = page.getByRole('region', { name: 'What this team owns' })
      await owned.getByRole('link', { name: scope.component, exact: true }).waitFor()
      await capture(page, 'payments-' + theme + '-320')
      await fits(page)
      const start = page.getByRole('link', { name: 'Create a service' })
      await start.focus()
      await page.keyboard.press('Enter')
      await page.getByRole('textbox', { name: 'App name' }).fill('orders-api')
      await page.getByRole('button', { name: 'Copy dry run' }).waitFor()
      await fits(page)
    })
  })
}

if (registry.service && registry.diagnostics) {
  test('the compiled specialist modules share the existing session and scoped release', async () => {
    await withBrowser(async page => {
      const state = await compiledPortal(page)
      state.session = true
      await page.goto('https://portal.test/')
      await page.getByRole('link', { name: 'Open Payments team' }).click()
      await page.getByRole('region', { name: 'What this team owns' })
        .getByRole('link', { name: scope.component, exact: true }).click()
      await page.getByRole('combobox', { name: 'Environment' }).selectOption('staging')
      await page.getByText(/example\.invalid\/test\/service:staging/).first().waitFor()
      await capture(page, 'service')
      await page.getByRole('navigation', { name: 'Service views' }).getByRole('link', { name: 'Diagnostics' }).click()
      await page.getByRole('heading', { name: /cannot pull its image/ }).waitFor()
      assert.equal(page.url(), 'https://portal.test' + workPath('diagnostics', scope))
      await capture(page, 'diagnostics')
      await fits(page)
      await page.goBack()
      await page.getByRole('heading', { name: /Deployment in staging/ }).waitFor()
      assert.equal(await page.getByRole('combobox', { name: 'Environment' }).inputValue(), 'staging')
    })
  })
}

if (registry.service || registry.diagnostics) {
  test('native entity shortcuts preserve staging and only list installed views', async () => {
    await withBrowser(async page => {
      const state = await compiledPortal(page)
      state.session = true
      const view = registry.service ? 'service' : 'diagnostics'
      await page.goto('https://portal.test' + workPath(view, scope))
      await page.getByRole('heading', { name: scope.component, exact: true }).waitFor()
      await page.waitForFunction(() => Object.keys(localStorage).some(key => key.startsWith('osp.visits.')))
      await page.getByRole('link', { name: 'Catalogue entry' }).click()
      const shortcuts = page.getByRole('navigation', { name: 'Service shortcuts' })
      await shortcuts.getByText('staging', { exact: true }).waitFor()
      const overview = shortcuts.getByRole('link', { name: 'Service overview' })
      const diagnostics = shortcuts.getByRole('link', { name: 'Diagnostics' })
      assert.equal(await overview.count(), registry.service ? 1 : 0)
      assert.equal(await diagnostics.count(), registry.diagnostics ? 1 : 0)
      await (registry.service ? overview : diagnostics).click()
      await page.waitForURL('https://portal.test' + workPath(view, scope))
      assert.equal(await page.getByRole('combobox', { name: 'Environment' }).inputValue(), 'staging')
      await page.goto('https://portal.test/catalog/team-payments/api/payments-osp-smoke-api-http')
      await shortcuts.getByText('staging', { exact: true }).waitFor()
      const api = shortcuts.getByRole('link', { name: 'API examples' })
      assert.equal(await api.count(), registry.api ? 1 : 0)
      assert.equal(await diagnostics.count(), registry.diagnostics ? 1 : 0)
    })
  })
}
