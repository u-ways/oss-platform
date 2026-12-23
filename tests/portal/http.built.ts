import assert from 'node:assert/strict'
import { test } from 'node:test'
import { appsGateway } from '../../platform/portal/gateway'
import { capture, fits, withBrowser } from './browser'
import { compiledPortal } from './built'
import { scope } from './example'

test('an invalid GraphQL schema never triggers a live introspection query', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page, 'dist', true, { type: 'graphql', content: 'type Query {' })
    state.session = state.deployed = true
    const outbound: string[] = []
    page.on('request', request => {
      if (new URL(request.url()).origin !== 'https://portal.test' && request.resourceType() === 'fetch') {
        outbound.push(request.url())
      }
    })
    await page.goto('https://portal.test/catalog/team-payments/api/payments-osp-smoke-api-http/try-out')
    await page.getByText(/Try Out needs a valid GraphQL schema/).waitFor()
    await page.getByRole('tab', { name: 'Definition', exact: true }).waitFor()
    assert.equal(await page.locator('.graphiql-container').count(), 0)
    assert.deepEqual(outbound, [])
  })
})

test('the compiled HTTP console restricts the actual Swagger request to development and disables redirects', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page, 'dist', true)
    state.session = true
    const path = 'https://portal.test/catalog/team-payments/api/payments-osp-smoke-api-http/try-out?environment=production'
    await page.goto(path)
    await page.getByText(/Try Out needs a verified public development endpoint/).waitFor()
    assert.equal(await page.locator('.swagger-ui').count(), 0)
    await page.getByRole('tab', { name: 'Definition', exact: true }).waitFor()

    // Capture the final Fetch request locally, before Chromium handles CORS or redirects.
    const endpoint = `${appsGateway.scheme}://development-${scope.namespace}${appsGateway.suffix}:${appsGateway.port}/${scope.component}-http`
    await page.evaluate(() => {
      const original = window.fetch.bind(window)
      window.fetch = async (input, options) => {
        const url = new URL(input instanceof Request ? input.url : input, location.origin)
        if (url.origin === location.origin) return original(input, options)
        const { method, redirect, credentials } = new Request(input, options)
        document.documentElement.dataset.outbound = JSON.stringify({ url, method, redirect, credentials })
        return Response.json({ status: 'ok' })
      }
    })
    state.deployed = true
    await page.getByRole('button', { name: 'Try again', exact: true }).click()
    await page.getByText('Development only', { exact: true }).waitFor()
    const target = page.getByRole('region', { name: 'Development target' })
    await target.getByText(endpoint, { exact: true }).waitFor()
    await target.getByText(scope.component, { exact: true }).waitFor()
    await target.getByText('http', { exact: true }).waitFor()
    await target.getByText('snapshot-development', { exact: true }).waitFor()
    await page.context().grantPermissions(['clipboard-read', 'clipboard-write'], { origin: 'https://portal.test' })
    await target.getByRole('button', { name: 'Copy URL' }).click()
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), endpoint)
    assert.doesNotMatch(await target.innerText(), /production|staging/i)
    const operation = page.locator('.swagger-ui .opblock-get').first()
    await operation.locator('.opblock-summary-control').click()
    await operation.locator('button.execute').waitFor()
    assert.equal(await page.locator('.swagger-ui .models:visible, .swagger-ui .info:visible').count(), 0)
    await operation.locator('.responses-inner > .responses-table select option').first().waitFor({ state: 'attached' })
    assert.equal(await operation.locator('.responses-inner > .responses-table:visible').count(), 0)
    assert.equal(await page.locator('html').getAttribute('data-outbound'), null)
    await operation.locator('button.execute').click()
    const result = await page.waitForFunction(() => document.documentElement.dataset.outbound)
    await operation.locator('.live-responses-table').getByText('200', { exact: true }).waitFor()
    await capture(page, 'http-console')
    assert.deepEqual(JSON.parse((await result.jsonValue())!), {
      url: endpoint + '/health', method: 'GET', redirect: 'error', credentials: 'omit',
    })
  })
})

test('OpenAPI separates the provider and owner from the registered contract without a deployment', async () => {
  await withBrowser(async page => {
    const source = JSON.stringify({
      openapi: '3.1.0', info: { title: 'Example', version: '1', description: 'Check that the service is ready.' },
      paths: { '/health': { get: { summary: 'Check readiness', responses: { 200: { description: 'Ready for requests' } } } } },
    })
    const state = await compiledPortal(page, 'dist', true, { type: 'openapi', content: source })
    state.session = true
    const path = 'https://portal.test/catalog/team-payments/api/payments-osp-smoke-api-http'
    await page.goto(path)
    const overview = page.getByRole('region', { name: 'HTTP API overview' })
    await overview.getByRole('link', { name: 'Payments', exact: true }).waitFor()
    await overview.getByRole('link', { name: 'osp-smoke-api', exact: true }).waitFor()
    await overview.getByText('Check that the service is ready.').waitFor()
    assert.doesNotMatch(await overview.innerText(), /\/health|Ready for requests|View source|Execute/)
    await capture(page, 'http-overview')
    await overview.getByRole('link', { name: 'View definition' }).click()
    await page.getByRole('heading', { name: 'OpenAPI definition' }).waitFor()
    const content = page.locator('.osp-portal').filter({ hasText: 'OpenAPI definition' })
    assert.doesNotMatch(await content.innerText(), /About this API|Provided by|Consumers|Execute/)
    const operation = content.locator('summary').filter({ hasText: '/health' })
    await operation.focus()
    await page.keyboard.press('Enter')
    await content.getByText(/Ready for requests/).first().waitFor()
    await capture(page, 'http-definition')
    await fits(page)
    await content.getByText('View source', { exact: true }).click()
    assert.equal(await content.locator('pre').last().textContent(), source)
    await content.getByRole('link', { name: 'Try out in development' }).click()
    await page.getByText(/Try Out needs a verified public development endpoint/).waitFor()
    assert.equal(page.url(), path + '/try-out')
  })
})
