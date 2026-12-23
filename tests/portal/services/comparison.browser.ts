import assert from 'node:assert/strict'
import { test } from 'node:test'
import { withPortal } from '../browser'
import { context, fixtures, ready, rows, serviceRows } from './data'

test('keyboard comparison switches the reference without changing the selected environment', async () => {
  await withPortal(async ({ page, mount }) => {
    const prod = { ...context, environment: 'production' }
    const records = [context, prod].flatMap(scope => {
      const { release } = fixtures(scope)
      const endpoint = scope === context
        ? { type: 'HTTP', schema: { type: 'openapi', content: '{"openapi":"3.1.0","paths":{}}' } }
        : { type: 'HTTP' }
      const workload = { ...release.spec.workload, endpoints: { http: endpoint } }
      return serviceRows(scope, { release: ready({ ...release, spec: { ...release.spec, workload } }) })
    })
    await mount({
      view: 'compare', context, width: 320,
      rows: [...records, ...rows({ ...context, environment: 'staging' }, { binding: { state: 'empty' } })],
      links: { canary: '/production/canary', api: '/development/api' },
    })
    await page.getByText(/OpenAPI definition added/).waitFor()
    const picker = page.getByRole('combobox', { name: 'Compare against' })
    await picker.focus()
    await page.keyboard.press('Home')
    await page.keyboard.press('Enter')
    await page.getByText(/OpenAPI definition removed/).waitFor()
    assert.equal(await picker.inputValue(), 'development')
    assert.equal(await page.getByRole('link', { name: 'View API' }).getAttribute('href'), '/development/api')
    assert.equal(await page.getByRole('link', { name: 'Rollout details' }).getAttribute('href'), '/production/canary')
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), true)
  })
})
