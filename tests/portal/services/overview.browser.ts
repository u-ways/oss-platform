import assert from 'node:assert/strict'
import { test } from 'node:test'
import { withPortal } from '../browser'
import { context, otherTeam, serviceRows } from './data'

test('overview discards delayed and previously rendered links when access changes', async () => {
  await withPortal(async ({ page, mount }) => {
    const links = { owner: '/groups/amber', api: '/ledger/api', compare: '/ledger/compare' }
    const rows = serviceRows()
    await mount({ view: 'service', context, rows, links, width: 320, theme: 'dark' })
    await page.getByRole('link', { name: 'View API' }).waitFor()
    assert.equal(await page.getByRole('link', { name: 'group:default/team-amber' }).getAttribute('href'), links.owner)
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), true)

    const newAccount = serviceRows(context, { component: { state: 'denied' } })
      .map(row => ({ ...row, delayMs: 250 }))
    await mount({ view: 'service', context, rows: newAccount, links })
    assert.equal(await page.locator('.osp-services a').count(), 0)
    await page.getByText(/Access denied/).waitFor()
    assert.equal(await page.locator('.osp-services a').count(), 0)

    const denied = serviceRows(otherTeam, { component: { state: 'denied' } }, 'example/blue-ledger')
    await mount({ view: 'service', context: otherTeam, rows: denied, links })
    await page.getByText(/Access denied/).waitFor()
    assert.equal(await page.locator('.osp-services a').count(), 0)
    assert.doesNotMatch(await page.locator('.osp-services').innerText(), /team-amber|example\/ledger/)

    const delayed = rows.map(row => ({ ...row, delayMs: row.source === 'release' ? 200 : 0 }))
    await mount({ view: 'service', context, rows: delayed, links })
    await page.getByText('Loading service…').waitFor()
    await mount({ view: 'service', context: otherTeam, rows: denied, links })
    await page.getByText(/Access denied/).waitFor()
    // Allow the earlier host to reply even if it ignores the abort signal.
    await page.waitForTimeout(250)
    assert.equal(await page.locator('.osp-services a').count(), 0)
    assert.doesNotMatch(await page.locator('.osp-services').innerText(), /team-amber|example\/ledger/)
  })
})
