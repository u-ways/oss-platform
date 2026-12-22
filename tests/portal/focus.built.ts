import assert from 'node:assert/strict'
import { test } from 'node:test'
import { withBrowser } from './browser'
import { compiledPortal } from './built'

test('keyboard focus on Home stays above the fixed mobile menu', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page)
    state.session = true
    await page.setViewportSize({ width: 320, height: 768 })
    await page.goto('https://portal.test/')
    await page.getByRole('button', { name: /Add .* in team-delivery/ }).waitFor()
    await page.getByRole('button', { name: /Add .* in team-payments/ }).waitFor()
    await page.getByRole('link', { name: 'Find a team', exact: true }).focus()
    let stars = 0
    for (let step = 0; step < 30; step++) {
      await page.keyboard.press('Tab')
      const control = await page.evaluate(() => {
        const active = document.activeElement
        if (!active?.closest('.osp-portal')) return undefined
        const box = active.getBoundingClientRect()
        const hit = document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2)
        return {
          visible: active.matches(':focus-visible') && getComputedStyle(active).outlineStyle !== 'none' &&
            active.contains(hit),
          star: active.matches('button[aria-pressed]'),
        }
      })
      if (!control) break
      assert.ok(control.visible, `Tab stop ${step + 1} must be visible and unobscured`)
      if (control.star) stars++
    }
    assert.equal(stars, 2)
  })
})
