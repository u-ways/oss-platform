import assert from 'node:assert/strict'
import { existsSync } from 'node:fs'
import { join } from 'node:path'
import { build } from 'esbuild'
import { chromium, type Page } from 'playwright-core'
import type { PortalContext, PortalHost, PortalView } from '../../platform/portal/contract'
import type { FixtureRow } from './fixture'

export type MountOptions = {
  context: PortalContext
  view: PortalView
  rows: FixtureRow[]
  links?: Partial<Record<Parameters<PortalHost['href']>[0], string>>
  theme?: 'light' | 'dark'
  width?: number
}

export async function capture(page: Page, name: string) {
  if (process.env.PORTAL_SCREENSHOTS === '1') {
    await page.screenshot({ path: join(process.cwd(), '.render/portal/screenshots', `${name}.png`), fullPage: true })
  }
}

export async function withBrowser(run: (page: Page) => Promise<void>, origin = 'https://portal.test') {
  const executablePath = join(process.cwd(), '.tools/bin/chromium-headless-shell')
  if (!existsSync(executablePath)) throw new Error('Run just install-tools for the pinned browser')
  const browser = await chromium.launch({ executablePath })
  try {
    const page = await browser.newPage({ serviceWorkers: 'block', offline: true })
    page.setDefaultTimeout(5000)
    const errors: Error[] = []
    page.on('pageerror', error => errors.push(error))
    await page.context().route('**/*', route => {
      const request = route.request()
      return request.isNavigationRequest() && new URL(request.url()).origin === origin
        ? route.fulfill({ contentType: 'text/html', body: '<!doctype html><html lang="en"><body style="margin:0;font:16px system-ui"><div id="root"></div></body></html>' })
        : route.abort()
    })
    await page.goto(origin + '/')
    await run(page)
    if (errors.length) throw errors[0]
  } finally {
    await browser.close()
  }
}

export async function bundle(entry: string) {
  const result = await build({
    entryPoints: [join(__dirname, entry)], bundle: true, write: false, platform: 'browser',
    define: { 'process.env.NODE_ENV': '"production"' },
  })
  return result.outputFiles[0].text
}

export async function withPortal(run: (driver: {
  page: Page
  mount: (options: MountOptions) => Promise<void>
}) => Promise<void>) {
  await withBrowser(async page => {
    await page.addStyleTag({ path: 'platform/portal/portal.css' })
    await page.addScriptTag({ content: await bundle('mount.js') })
    await run({
      page,
      async mount(options) {
        await page.setViewportSize({ width: options.width ?? 1280, height: 900 })
        await page.evaluate(props => window.mountView(props), options)
      },
    })
  })
}

export async function fits(page: Page) {
  const overflow = await page.evaluate(() => {
    const root = document.documentElement
    const warnings = root.scrollWidth > innerWidth ? ['page'] : []
    for (const element of document.querySelectorAll<HTMLElement>('.osp-portal :is(button, input, select, summary, a[href])')) {
      const rect = element.getBoundingClientRect()
      if (rect.width && (rect.left < -1 || rect.right > innerWidth + 1 ||
          element.clientWidth && element.scrollWidth > element.clientWidth + 2 && element.tagName !== 'INPUT')) {
        warnings.push(element.tagName + '.' + element.className)
      }
    }
    return warnings
  })
  assert.deepEqual(overflow, [])
}
