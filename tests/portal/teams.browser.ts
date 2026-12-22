import assert from 'node:assert/strict'
import { test } from 'node:test'
import { workPath } from '../../platform/portal/routes'
import { withBrowser } from './browser'
import { start } from './siteDriver'
import { scope } from './example'

const group = '/catalog/default/group/team-payments'
const api = '/catalog/team-payments/api/payments-osp-smoke-api-http'
const service = '/catalog/team-payments/component/osp-smoke-api'

test('a directory search opens one Group with each authorised resource exactly once', async () => {
  await withBrowser(async page => {
    await start(page, '/teams')
    const search = page.getByRole('searchbox', { name: 'Search teams' })
    await search.fill('unlisted')
    await page.getByText('No matching teams.').waitFor()
    await page.getByRole('button', { name: 'Clear search' }).click()
    await page.getByRole('link', { name: 'Delivery', exact: true }).waitFor()
    await search.fill('PAYM')
    const team = page.getByRole('link', { name: 'Payments', exact: true })
    assert.equal(await team.getAttribute('href'), group)
    await team.click()
    await page.getByRole('heading', { name: 'Payments', exact: true }).waitFor()
    await page.getByText('Services for payments.').waitFor()
    const owned = page.getByRole('region', { name: 'What this team owns' })
    const link = owned.getByRole('link', { name: scope.component, exact: true })
    assert.equal(await link.getAttribute('href'), workPath('service', { ...scope, environment: 'development' }))
    assert.equal(await owned.getByRole('link', { name: 'Payments' }).getAttribute('href'), '/catalog/team-payments/system/payments')
    assert.equal(await owned.locator(`a[href="${api}"]`).count(), 1)
    assert.doesNotMatch(await owned.innerHTML(), /delivery/)
    await link.click()
    await page.getByText('team-payments · development · ready').waitFor()
    await page.goBack()
    await page.getByRole('heading', { name: 'Payments' }).waitFor()
    await start(page, '/')
    await page.getByRole('heading', { name: 'Last team' }).waitFor()
    await page.getByRole('button', { name: 'Forget team' }).click()
    await start(page, '/')
    await page.getByRole('link', { name: 'Open Payments team' }).waitFor()
    assert.equal(await page.getByRole('heading', { name: 'Last team' }).count(), 0)
  })
})

test('the managed overview explains the review path and never probes or pre-pairs the companion', async () => {
  await withBrowser(async page => {
    const requests: string[] = []
    page.context().on('request', request => {
      if (new URL(request.url()).hostname === '127.0.0.1') requests.push(request.url())
    })
    await start(page, group, { modules: 'none' })
    await page.getByText('teams/payments.yaml').waitFor()
    const link = page.getByRole('link', { name: 'Manage teams' })
    assert.equal(await link.getAttribute('href'), 'http://127.0.0.1:8765/')
    assert.equal(await link.getAttribute('target'), '_blank')
    assert.match(await link.getAttribute('rel') ?? '', /noreferrer/)
    assert.equal(await page.getByRole('link', { name: scope.component, exact: true }).getAttribute('href'), service)
    await page.getByText('How is access published?').click()
    for (const text of ['just plan-teams', 'just apply-teams', 'main']) await page.getByText(text, { exact: true }).waitFor()
    await page.getByText('Companion unavailable?').click()
    await page.getByText('just serve-teams').waitFor()
    assert.deepEqual(requests, [])
    const popup = page.context().waitForEvent('page')
    await link.click()
    const window = await popup
    await window.close()
    assert.deepEqual(requests, ['http://127.0.0.1:8765/'])
    await page.getByRole('link', { name: 'All teams' }).click()
    await page.getByRole('heading', { name: 'Teams', exact: true }).waitFor()
  })
})

test('a confirmed empty team offers setup while denial and failure leave other sections usable', async () => {
  await withBrowser(async page => {
    for (const omit of ['services', 'component']) {
      await start(page, group, { omit })
      await page.getByText(/No services are visible to you/).waitFor()
      assert.equal(await page.getByRole('link', { name: 'Start the guided setup' }).getAttribute('href'),
        '/start-service?team=payments')
      assert.doesNotMatch(await page.locator('#root').innerHTML(), /osp-smoke-api/)
    }
    for (const scenario of [{ deny: 'component' }, { deny: 'definition' }, { unavailable: 'component' }]) {
      await start(page, group, scenario)
      await page.getByText(scenario.deny ? /Access denied for services/ : /Unable to load services/).waitFor()
      await page.getByRole('link', { name: 'Payments', exact: true }).waitFor()
      assert.doesNotMatch(await page.locator('#root').innerHTML(), /No services|osp-smoke-api/)
      await page.evaluate(() => { window.scenario = {} })
      await page.getByRole('button', { name: 'Try again' }).first().click()
      await page.locator(`a[href="${api}"]`).waitFor()
    }
  })
})

test('a missing Group does not restore a team preference, resource list or access file', async () => {
  await withBrowser(async page => {
    await start(page, group)
    await page.getByText('teams/payments.yaml').waitFor()
    await start(page, group, { omit: 'group' })
    await page.getByText('This team is no longer available.').waitFor()
    assert.doesNotMatch(await page.locator('#root').innerHTML(), /payments|osp-smoke-api/i)
    await start(page, '/', { omit: 'group' })
    await page.getByRole('link', { name: 'Open Delivery team' }).waitFor()
    assert.equal(await page.getByRole('heading', { name: 'Last team' }).count(), 0)
    await start(page, group, { deny: 'group' })
    await page.getByText(/Access denied for this team/).waitFor()
    assert.doesNotMatch(await page.locator('#root').innerHTML(), /payments|osp-smoke-api/i)
  })
})
