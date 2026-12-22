import assert from 'node:assert/strict'
import { test } from 'node:test'
import { withPortal } from '../browser'
import { apiRows, gateway, http } from './api-data'
import { context, ready } from './data'

test('keyboard copy handles public, protected and clipboard-denied requests without contacting the app', async () => {
  await withPortal(async ({ page, mount }) => {
    const requests: string[] = []
    page.on('request', request => {
      if (request.url().includes(gateway.host) || request.url().includes('.invalid')) requests.push(request.url())
    })
    await mount({
      context, view: 'api', rows: apiRows(), theme: 'dark', width: 320,
      links: { definition: '/apis/ledger' },
    })
    const health = page.getByRole('button', { name: 'Copy GET /health example' })
    await health.waitFor()
    await page.evaluate(() => {
      const log: string[] = []
      Object.defineProperty(navigator, 'clipboard', {
        configurable: true,
        value: {
          async writeText(value: string) {
            if (log.length === 2) throw new Error('Clipboard permission denied')
            log.push(value)
            document.body.dataset.copied = value
          },
        },
      })
    })
    await health.focus()
    await page.keyboard.press('Enter')
    await page.getByText('Example copied.').first().waitFor()
    const publicExample = await page.getAttribute('body', 'data-copied')
    assert.match(publicExample ?? '', /ledger-http\/health'/)
    assert.doesNotMatch(publicExample ?? '', /Bearer|TOKEN/)

    const summary = page.locator('summary').filter({ hasText: '/greetings/{name}' })
    await summary.focus()
    await page.keyboard.press('Enter')
    await page.keyboard.press('Tab')
    const greeting = page.getByRole('button', { name: 'Copy GET /greetings/{name} example' })
    assert.equal(await greeting.evaluate(element => element === document.activeElement), true)
    await page.keyboard.press('Space')
    await page.waitForFunction(() => document.body.dataset.copied?.includes('/greetings/capstone'))
    assert.match(await page.getAttribute('body', 'data-copied') ?? '', /Authorization: Bearer <TOKEN>/)
    await greeting.press('Enter')
    await page.getByText(/Clipboard unavailable/).waitFor()
    assert.equal(await page.evaluate(() => window.getSelection()?.toString()), await page.getAttribute('body', 'data-copied'))
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), true)
    assert.equal(await page.locator('a[href*="openchoreoapis"]').count(), 0)
    assert.deepEqual(requests, [])
  })
})

test('selecting another endpoint changes the definition and never reuses the old route', async () => {
  await withPortal(async ({ page, mount }) => {
    const alternate = http({ openapi: '3.1.0', paths: { '/status': { get: {} } } })
    const rows = apiRows({ route: ready([gateway]) }, { http: http(), secondary: alternate })
    await mount({ view: 'api', context, rows, width: 800, links: { definition: '/apis/ledger-http' } })
    await page.getByRole('button', { name: 'Copy GET /health example' }).waitFor()
    await page.getByRole('combobox', { name: 'Endpoint' }).selectOption('secondary')
    await page.getByText(/No external route has been observed/).waitFor()
    assert.match(await page.locator('.osp-services').innerText(), /\/status/)
    assert.equal(await page.locator('.osp-services pre').count(), 0)
    const native = page.getByRole('link', { name: 'Open default API and Try Out' })
    assert.equal(await native.getAttribute('href'), '/apis/ledger-http')
    await page.getByText(/endpoint may differ from this preview/).waitFor()
  })
})
