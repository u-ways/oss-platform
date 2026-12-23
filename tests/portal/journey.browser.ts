import { test } from 'node:test'
import assert from 'node:assert/strict'
import type { Locator, Page } from 'playwright-core'
import { registry } from '../../platform/portal/available'
import { workPath } from '../../platform/portal/routes'
import { capture, fits, withBrowser } from './browser'
import { scope } from './example'
import { start } from './siteDriver'

async function activate(page: Page, target: Locator) {
  await target.waitFor()
  for (let i = 0; i < 70; i++) {
    await page.keyboard.press('Tab')
    if (await target.evaluate(element => document.activeElement === element)) {
      const focus = await target.evaluate(element => {
        const style = getComputedStyle(element)
        return element.matches(':focus-visible') && style.outlineStyle !== 'none' && parseFloat(style.outlineWidth) >= 2
      })
      assert.ok(focus, 'keyboard focus must be visible')
      await page.keyboard.press('Enter')
      return
    }
  }
  assert.fail('No keyboard path to ' + await target.innerText())
}

async function journey(page: Page, width: number, theme: 'light' | 'dark', installed: boolean) {
  await page.setViewportSize({ width, height: 820 })
  await start(page, '/', { modules: installed ? 'installed' : 'both' })
  await page.evaluate(value => { document.body.dataset.themeMode = value }, theme)
  const link = (name: string) => page.getByRole('link', { name, exact: true })
  const nav = page.getByRole('navigation', { name: 'Service views' })
  await link('Open Payments team').waitFor()
  assert.equal(await page.locator('.osp-portal').evaluate(element => getComputedStyle(element).colorScheme), theme)
  await fits(page)
  await activate(page, link('Find a team'))
  await link('Payments').waitFor()
  await fits(page)
  await activate(page, link('Payments'))
  await link(scope.component).waitFor()
  await fits(page)
  await activate(page, link(scope.component))
  const environment = page.getByRole('combobox', { name: 'Environment' })
  await environment.waitFor()
  await environment.focus()
  await page.keyboard.press('ArrowDown')
  await page.waitForURL('https://portal.test' + workPath('service', scope))
  await page.getByRole('heading', { name: installed ? /Deployment in staging/ : 'Release details' }).waitFor()
  if (installed) await page.getByText(/example\.invalid\/test\/service:staging/).first().waitFor()
  await fits(page)
  await activate(page, nav.getByRole('link', { name: 'Diagnostics' }))
  await page.waitForURL('https://portal.test' + workPath('diagnostics', scope))
  await page.getByRole('heading', { name: installed ? /cannot pull its image/ : 'Investigate this release' }).waitFor()
  assert.equal(await environment.inputValue(), 'staging')
  await fits(page)
  if (installed) await capture(page, `diagnostics-${theme}-${width}`)
  await page.goBack()
  await nav.getByRole('link', { name: 'Overview' }).waitFor()
  assert.equal(page.url(), 'https://portal.test' + workPath('service', scope))
  assert.equal(await environment.inputValue(), 'staging')
  await activate(page, link('Home'))
  const recent = page.getByRole('region', { name: 'Recently visited' })
  await recent.getByText(/staging/).waitFor()
  await fits(page)
  await activate(page, link('Open Payments team'))
  assert.equal(await link(scope.component).getAttribute('href'), workPath('service', scope))
  await activate(page, link('Create a service'))
  await page.getByRole('combobox', { name: 'Team' }).selectOption('payments')
  await page.getByRole('textbox', { name: 'App name' }).fill('orders-api')
  const copy = page.getByRole('button', { name: 'Copy dry run' })
  await copy.waitFor()
  await fits(page)
  await activate(page, copy)
  await page.getByText(/Copy failed|Copied to the clipboard/).waitFor()
  await fits(page)
}

for (const theme of ['light', 'dark'] as const) {
  for (const width of [320, 1280]) {
    test(`keyboard journey with contract fixtures at ${width}px in ${theme} mode`, async () => {
      await withBrowser(page => journey(page, width, theme, false))
    })
    if (registry.service && registry.diagnostics) {
      test(`installed service and diagnostics journey at ${width}px in ${theme} mode`, async () => {
        await withBrowser(page => journey(page, width, theme, true))
      })
    }
  }
}
