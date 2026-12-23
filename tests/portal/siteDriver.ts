import type { Page } from 'playwright-core'
import { bundle } from './browser'
import type { Scenario } from './site'

export async function start(page: Page, path: string, scenario: Scenario = {}) {
  await page.goto(new URL(path, page.url()).href)
  await page.evaluate(settings => { window.scenario = settings }, scenario)
  await page.addStyleTag({ path: 'platform/portal/portal.css' })
  await page.addScriptTag({ content: await bundle('site.js') })
}
