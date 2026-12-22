import { test } from 'node:test'
import assert from 'node:assert/strict'
import { withBrowser, capture } from './browser'
import { start } from './siteDriver'
import { scope } from './example'

const setup = '/start-service?team=payments'
const dryRun = 'just run-osp app create orders-api --team payments --dry-run'

declare global {
  interface Window { copies: string[] }
}

test('Home and the Group lead to a scoped, copy-only app preview', async () => {
  await withBrowser(async page => {
    await start(page, '/')
    await page.getByRole('link', { name: 'Create a service' }).click()
    await page.getByRole('combobox', { name: 'Team', exact: true }).selectOption('payments')
    await page.getByLabel('App name', { exact: true }).fill('orders-api')
    await page.getByText(dryRun, { exact: true }).waitFor()
    await page.getByText('u-ways/orders-api').waitFor()
    for (const step of ['gh auth login', 'just open-tunnels openchoreo', 'just login-occ', 'development']) {
      await page.getByText(step, { exact: true }).waitFor()
    }
    await page.getByText(/external CI/).waitFor()
    const guide = await page.getByRole('link', { name: 'Open the app creation guide' }).getAttribute('href')
    assert.equal(guide, 'https://github.com/u-ways/oss-platform/blob/main/docs/osp-cli.md#create-an-app')
    await page.evaluate(() => {
      window.copies = []
      Object.defineProperty(navigator, 'clipboard', { value: { writeText: async (text: string) => window.copies.push(text) } })
    })
    const before = await page.evaluate(() => window.requests)
    await page.getByRole('button', { name: 'Copy dry run' }).click()
    await page.getByText('Copied to the clipboard. Nothing has run.').waitFor()
    await page.getByRole('button', { name: 'Copy doctor' }).click()
    assert.deepEqual(await page.evaluate(() => window.copies), [dryRun, 'just run-osp doctor'])
    assert.deepEqual(await page.evaluate(() => window.requests), before)
    assert.equal(await page.locator('form,iframe,object').count(), 0)
    assert.doesNotMatch(page.url(), /orders-api/)
    await capture(page, 'preview')
    await page.getByRole('link', { name: 'Payments', exact: true }).click()
    await page.getByText('List apps in the terminal').click()
    await page.getByRole('button', { name: 'Copy app list' }).click()
    assert.equal(await page.evaluate(() => window.copies.at(-1)), 'just run-osp app list --team payments')
    await page.getByRole('link', { name: 'Create a service' }).click()
    await page.getByRole('option', { name: 'Payments' }).waitFor({ state: 'attached' })
    assert.equal(new URL(page.url()).pathname + new URL(page.url()).search, setup)
    assert.equal(await page.getByRole('combobox', { name: 'Team', exact: true }).inputValue(), 'payments')
  })
})

test('returning from the guide rechecks access without losing the current account’s valid preview', async () => {
  await withBrowser(async page => {
    await start(page, '/start-service')
    const teams = page.getByRole('combobox', { name: 'Team', exact: true })
    const app = page.getByLabel('App name', { exact: true })
    await teams.selectOption('payments')
    await app.fill('orders-api')
    await page.getByText(dryRun, { exact: true }).waitFor()
    async function resume() {
      await page.evaluate(() => {
        window.requests = []
        document.dispatchEvent(new Event('visibilitychange'))
      })
      await page.waitForFunction(() => window.requests.some(url => url.includes('kind%3Dgroup')))
      await page.getByRole('option', { name: 'Delivery' }).waitFor({ state: 'attached' })
    }
    await resume()
    assert.equal(await app.inputValue(), 'orders-api')
    assert.equal(await teams.inputValue(), 'payments')
    await page.getByText(dryRun, { exact: true }).waitFor()
    assert.doesNotMatch(await page.evaluate(() =>
      JSON.stringify([window.requests, localStorage, sessionStorage, location.href, history.state])), /orders-api/)
    await page.evaluate(() => { window.scenario = { omit: 'group' } })
    await resume()
    assert.equal(await teams.inputValue(), '')
    assert.equal(await page.getByRole('button', { name: 'Copy dry run' }).count(), 0)
    await teams.selectOption('delivery')
    await page.getByRole('button', { name: 'Copy dry run' }).waitFor()
    await page.evaluate(() => window.changeUser('another'))
    await page.waitForFunction(() => document.querySelector<HTMLInputElement>('input')?.value === '')
    assert.equal(await teams.inputValue(), '')
    assert.doesNotMatch(await page.locator('#root').innerHTML(), /orders-api/)
  })
})

test('unknown, duplicate and hostile team choices or app names never reach a command', async () => {
  await withBrowser(async page => {
    for (const value of ['missing', 'payments%3Bid', 'payments&team=delivery', 'payments&extra=something']) {
      await start(page, `/start-service?team=${value}`)
      await page.getByText('Choose a listed team.').waitFor()
      await page.getByLabel('App name', { exact: true }).fill('orders-api')
      assert.equal(await page.getByRole('combobox', { name: 'Team', exact: true }).getAttribute('aria-invalid'), 'true')
      assert.doesNotMatch(await page.locator('#root').innerHTML(), /just run-osp app create|payments;id|something/)
    }
    await start(page, setup)
    const app = page.getByLabel('App name', { exact: true })
    await page.getByRole('option', { name: 'Payments' }).waitFor({ state: 'attached' })
    for (const value of ['orders-api;id', 'a'.repeat(41), 'orders--api', 'orders-api ', 'payments', 'delivery',
      'oss-platform', 'fastapi-app-template', 'oss-security-workflows', '$(command)', '--help']) {
      await app.fill(value)
      assert.equal(await app.getAttribute('aria-invalid'), 'true')
      assert.equal(await page.getByRole('button', { name: 'Copy dry run' }).count(), 0)
      assert.doesNotMatch(await page.locator('#root').innerText(), /just run-osp app create/)
    }
    await app.fill('orders-api')
    await page.getByText(dryRun).waitFor()
    await app.evaluate(element => {
      const data = new DataTransfer()
      data.setData('text/plain', 'orders-\napi')
      element.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
    })
    await page.getByText('Use a single line for the app name.').waitFor()
    assert.equal(await page.getByRole('button', { name: 'Copy dry run' }).count(), 0)
  })
})

test('when clipboard access fails the exact text stays selectable and feedback resets on editing', async () => {
  await withBrowser(async page => {
    await start(page, setup)
    await page.evaluate(() => Object.defineProperty(navigator, 'clipboard', {
      value: { writeText: async () => { throw new Error('blocked') } },
    }) && null)
    const input = page.getByRole('textbox', { name: 'App name' })
    await input.fill('orders-api')
    await page.getByRole('button', { name: 'Copy dry run' }).click()
    await page.getByRole('alert').filter({ hasText: 'Copy failed' }).waitFor()
    assert.equal(await page.evaluate(() => window.getSelection()?.toString()), dryRun)
    await input.fill('invoices')
    assert.equal(await page.getByText(/Copy failed/).count(), 0)
    await page.getByText('just run-osp app create invoices --team payments --dry-run').waitFor()
  })
})

test('an existing result opens only after an exact, fresh component match', async () => {
  await withBrowser(async page => {
    await start(page, setup, { omit: 'component', modules: 'none' })
    await page.getByLabel('App name', { exact: true }).fill(scope.component)
    const result = page.getByRole('link', { name: 'Open osp-smoke-api' })
    await page.getByText(/Once registered/).waitFor()
    assert.equal(await result.count(), 0)
    await page.evaluate(() => { window.scenario = { deny: 'definition' } })
    await page.getByRole('button', { name: 'Check the catalogue again' }).click()
    await page.getByText(/Access denied for this service/).waitFor()
    assert.equal(await result.count(), 0)
    await page.evaluate(() => { window.scenario = {} })
    await page.getByRole('button', { name: 'Check the catalogue again' }).click()
    assert.equal(await result.getAttribute('href'), '/catalog/team-payments/component/osp-smoke-api')
    await page.getByRole('combobox', { name: 'Team', exact: true }).selectOption('delivery')
    assert.doesNotMatch(await page.locator('#root').innerHTML(), /\/catalog\/team-payments/)
  })
})
