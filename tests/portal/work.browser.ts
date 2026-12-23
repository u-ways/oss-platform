import assert from 'node:assert/strict'
import { test } from 'node:test'
import { workPath } from '../../platform/portal/routes'
import { withBrowser } from './browser'
import { start } from './siteDriver'
import { scope, partner } from './example'

const service = workPath('service', scope)

test('native back and refresh retain selection, including across optional views', async () => {
  await withBrowser(async page => {
    await start(page, service)
    await page.getByText('team-payments · staging · ready').waitFor()
    await page.getByRole('link', { name: 'Diagnostics' }).click()
    assert.equal(page.url(), 'https://portal.test' + workPath('diagnostics', scope))
    await page.getByText('Investigate this release').waitFor()
    await page.goBack()
    await page.getByText('Release details').waitFor()
    assert.equal(page.url(), 'https://portal.test' + service)
    await page.getByLabel('Environment').selectOption('production')
    await page.getByText('team-payments · production · ready').waitFor()
    await start(page, page.url().slice('https://portal.test'.length))
    await page.getByText('team-payments · production · ready').waitFor()
  })
})

test('late service reads lose a race with an account and namespace change', async () => {
  await withBrowser(async page => {
    await start(page, service, { delay: 300 })
    await page.waitForFunction(() => window.requests.some(url => url.includes('/definition?')))
    await page.evaluate(path => {
      window.changeUser('second')
      window.visit(path)
    }, workPath('service', partner))
    await page.getByText('team-delivery · staging · ready').waitFor()
    await page.waitForTimeout(350)
    assert.doesNotMatch(await page.locator('body').innerHTML(), /payments/i)
    await page.evaluate(path => window.visit(path), service)
    await page.getByText('Choose a service and environment you can access.').waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /payments|delivery|osp-smoke-api/i)
  })
})

test('a denied direct route discloses no service, team or link', async () => {
  await withBrowser(async page => {
    await start(page, service, { deny: 'definition' })
    await page.getByText(/Access denied/).waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /payments|osp-smoke-api/i)
    await page.evaluate(() => { window.scenario = {} })
    await page.getByRole('button', { name: 'Try again' }).click()
    await page.getByText('team-payments · staging · ready').waitFor()
  })
})

test('missing modules fall back to catalogue pages without dead tabs', async () => {
  await withBrowser(async page => {
    for (const modules of ['none', 'services', 'operations'] as const) {
      await start(page, service, { modules })
      await page.getByRole('link', { name: 'Catalogue entry' }).waitFor()
      assert.equal(await page.getByRole('link', { name: 'Diagnostics' }).count(), modules === 'operations' ? 1 : 0)
      assert.equal(await page.getByRole('link', { name: 'Overview' }).count(), modules === 'services' ? 1 : 0)
      if (modules !== 'services') assert.equal(await page.getByRole('link', { name: 'Open the service in the catalogue' }).getAttribute('href'),
        '/catalog/team-payments/component/osp-smoke-api')
    }
  })
})

test('denied environments never appear in the picker, links or restored selection', async () => {
  await withBrowser(async page => {
    await start(page, service, { deny: 'production' })
    await page.getByText('team-payments · staging · ready').waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /production/)
    await page.evaluate(path => window.visit(path), workPath('service', { ...scope, environment: 'production' }))
    await page.getByText(/Access denied/).waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /production|payments|osp-smoke-api/)
    await page.goBack()
    await page.getByText('team-payments · staging · ready').waitFor()
  })
})
