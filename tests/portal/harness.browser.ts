import assert from 'node:assert/strict'
import { test } from 'node:test'
import { registry } from '../../platform/portal/available'
import { withPortal } from './browser'

test('the browser harness loads the available registry with no live data', async () => {
  await withPortal(async ({ page, mount }) => {
    await mount({
      view: 'service', context: { namespace: 'team-blue', project: 'blue', component: 'web', environment: 'staging' },
      rows: [], width: 320, theme: 'dark',
    })
    assert.equal(await page.locator('main').count(), 1)
    assert.equal(await page.getByText('View unavailable', { exact: true }).count(), registry.service ? 0 : 1)
    assert.equal(await page.locator('main').evaluate(el => getComputedStyle(el).colorScheme), 'dark')
  })
})
