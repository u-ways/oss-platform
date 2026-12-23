import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { registry } from '../../platform/portal/available'
import { workPath } from '../../platform/portal/routes'
import { capture, fits, withBrowser } from './browser'
import { compiledPortal } from './built'
import { scope } from './example'
import { broker, publisher, receiptPath, worker } from './receipts'

const origin = 'https://portal.test'
const source = readFileSync('examples/payments-receipts/asyncapi.yaml', 'utf8')
const example = JSON.parse(source).channels.receipts.messages.ReceiptRequested.examples[0].payload

test('the compiled APIs page opens the processed message, its source, both services and the original HTTP API', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page, 'dist', true)
    const external: string[] = []
    page.on('request', request => { if (new URL(request.url()).origin !== origin) external.push(request.url()) })
    page.on('websocket', socket => external.push(socket.url()))
    await page.goto(origin + '/api-docs')
    await page.getByRole('button', { name: /sign in/i }).first().click()
    const contract = page.getByRole('region', { name: 'Message contract' })
    const receipt = page.getByRole('link', { name: 'Payment receipts', exact: true })
    const http = page.locator('a[href="/catalog/team-payments/api/payments-osp-smoke-api-http"]', { hasText: 'osp-smoke-api HTTP API' })
    await http.waitFor()
    assert.equal(await receipt.count(), 1)
    assert.equal(await receipt.getAttribute('href'), receiptPath)
    await receipt.press('Enter')
    await contract.getByText('payments.receipt.requested.v1', { exact: true }).waitFor()
    await contract.getByRole('link', { name: worker.component }).waitFor()
    await contract.getByRole('link', { name: publisher.component }).waitFor()
    await contract.getByRole('link', { name: broker.component }).waitFor()
    assert.doesNotMatch(await page.locator('body').innerText(), /Try Out|Some related entities|No deployments/i)
    await contract.locator('summary').filter({ hasText: 'Payload schema' }).press('Enter')
    await contract.getByText('requestId', { exact: true }).waitFor()
    await page.context().grantPermissions(['clipboard-read', 'clipboard-write'], { origin })
    await contract.getByRole('button', { name: 'Copy example' }).press('Enter')
    await contract.getByText('Example copied.').waitFor()
    assert.deepEqual(JSON.parse(await page.evaluate(() => navigator.clipboard.readText())), example)
    await capture(page, 'payment-receipts')
    await contract.getByRole('link', { name: 'Open definition' }).click()
    await page.waitForURL(origin + receiptPath + '/definition')
    await page.getByRole('heading', { name: 'AsyncAPI definition' }).waitFor()
    assert.equal(await page.locator('.osp-portal pre').textContent(), source)
    await page.goBack()
    await contract.getByRole('link', { name: 'Payments', exact: true }).click()
    const owned = page.getByRole('region', { name: 'What this team owns' })
    await owned.getByRole('link', { name: worker.component }).waitFor()
    await owned.getByRole('link', { name: publisher.component }).waitFor()
    await owned.getByRole('link', { name: 'osp-smoke-api HTTP API' }).waitFor()
    assert.equal(await owned.locator(`a[href="${receiptPath}"]`).count(), 1)
    await owned.locator(`a[href="${receiptPath}"]`).click()
    if (registry.service && registry.api && registry.architecture) {
      for (const service of [worker, publisher]) {
        await contract.getByRole('link', { name: service.component }).click()
        await page.waitForURL(origin + workPath('service', service))
        await page.getByText('This environment has no release binding.').waitFor()
        await page.getByRole('link', { name: 'Architecture', exact: true }).click()
        await page.getByRole('link', { name: broker.component }).waitFor()
        await receipt.click()
      }
    }
    await contract.getByRole('link', { name: worker.component }).waitFor()
    if (registry.service && registry.api) {
      await contract.getByRole('link', { name: broker.component }).click()
      await page.waitForURL(origin + workPath('service', broker))
      await page.getByText('This environment has no release binding.').waitFor()
      assert.doesNotMatch(await page.locator('.osp-portal').innerText(), /Payment receipts|Sends|Receives/)
      await page.getByRole('link', { name: 'API examples' }).click()
      await page.getByText('No native API link is available for this selection.').waitFor()
      assert.doesNotMatch(await page.locator('.osp-portal').innerText(), /HTTP|OpenAPI|Try Out|ReceiptRequested|Copy example/)
    }
    assert.deepEqual(external, [])
    assert.equal(state.redirects.length, 1)

    // The same account can still explore the bound HTTP release, follow
    // its observed route and open the native console without sending a request.
    state.deployed = true
    if (registry.api) {
      await page.goto(origin + workPath('api', scope))
      await page.getByRole('button', { name: 'Copy GET /health example' }).waitFor()
      assert.match(await page.locator('.osp-services pre').innerText(), /osp-smoke-api-http\/health/)
      await page.getByRole('link', { name: 'Open registered API and Try Out' }).click()
      await page.getByText('API Definition: payments-osp-smoke-api-http', { exact: true }).waitFor()
      await page.getByText('Try Out', { exact: true }).click()
      await page.locator('.swagger-ui').getByText('/health', { exact: true }).first().waitFor()
    }
  })
})

test('an inaccessible worker and broker leave no broken links in the compiled message view', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page, 'dist', true)
    state.session = true
    state.hidden.add('component:team-payments/receipt-worker')
    state.hidden.add('component:team-platform/receipt-queue')
    await page.setViewportSize({ width: 320, height: 820 })
    await page.goto(origin + receiptPath)
    await page.getByRole('button', { name: 'Copy example' }).waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /receipt-worker|receipt-queue|Try Out/)
    await fits(page)
    await page.goto(origin + '/catalog/team-payments/component/receipt-publisher')
    await page.locator('svg#dependency-graph').getByText('Payment receipts', { exact: true }).waitFor()
    if (registry.service || registry.diagnostics) await page.getByRole('link', { name: 'Payment receipts', exact: true }).waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /receipt-worker|receipt-queue|Some related entities/)
  })
})

test('returning to the same native component clears revoked access in the diagram and shortcuts', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page, 'dist', true)
    state.session = true
    const path = '/catalog/team-payments/component/receipt-worker'
    await page.goto(origin + path)
    const graph = page.locator('svg#dependency-graph')
    await graph.getByText(/receipt-queue/).first().waitFor()
    if (registry.service || registry.diagnostics) await page.getByRole('link', { name: 'Payment receipts', exact: true }).click()
    else await graph.getByText('Payment receipts', { exact: true }).click()
    await page.getByRole('button', { name: 'Copy example' }).waitFor()
    state.hidden.add('component:team-payments/receipt-publisher')
    state.hidden.add('api:team-payments/payment-receipts')
    state.hidden.add('component:team-platform/receipt-queue')
    await page.goBack()
    await graph.getByText(/receipt-worker/).first().waitFor()
    if (registry.service || registry.diagnostics) await page.getByRole('navigation', { name: 'Service shortcuts' }).waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /receipt-publisher|receipt-queue|Some related entities|payment-receipts|Payment receipts/)
    if (registry.service && registry.architecture) {
      await page.getByRole('link', { name: 'Service overview' }).click()
      await page.getByText('This environment has no release binding.').waitFor()
      assert.doesNotMatch(await page.locator('body').innerHTML(), /receipt-publisher|receipt-queue|Payment receipts/)
      await page.getByRole('link', { name: 'Architecture', exact: true }).click()
      await page.getByText(/No runtime relationships could be verified/).waitFor()
      assert.doesNotMatch(await page.locator('body').innerHTML(), /receipt-publisher|receipt-queue|Payment receipts/)
    }
  })
})

test('the compiled native definition rejects a stale API when the publisher is hidden', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page, 'dist', true)
    state.session = true
    await page.goto(origin + '/api-docs')
    const receipt = page.getByRole('link', { name: 'Payment receipts', exact: true })
    await receipt.click()
    const definition = page.getByRole('link', { name: 'Open definition' })
    await definition.waitFor()
    state.hidden.add('component:team-payments/receipt-publisher')
    state.hidden.add('api:team-payments/payment-receipts')
    await definition.click()
    await page.getByText(/This message is unavailable/).waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /receipt-publisher|receipt-queue|receipt-worker|requestId|ReceiptRequested/)
    await page.getByRole('link', { name: 'Browse APIs' }).click()
    await page.getByRole('link', { name: 'osp-smoke-api HTTP API' }).first().waitFor()
    assert.equal(await receipt.count(), 0)
  })
})
