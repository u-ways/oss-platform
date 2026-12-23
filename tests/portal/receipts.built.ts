import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { registry } from '../../platform/portal/available'
import { workPath } from '../../platform/portal/routes'
import { capture, fits, withBrowser } from './browser'
import { compiledPortal } from './built'
import { scope } from './example'
import { broker, publisher, receiptFile, receiptPath, receiptRepository, worker } from './receipts'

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
    const overview = page.getByRole('region', { name: 'Message overview' })
    const receipt = page.getByRole('link', { name: 'Payment receipts', exact: true })
    const http = page.locator('a[href="/catalog/team-payments/api/payments-osp-smoke-api-http"]', { hasText: 'osp-smoke-api HTTP API' })
    await http.waitFor()
    assert.equal(await receipt.count(), 1)
    assert.equal(await receipt.getAttribute('href'), receiptPath)
    await page.getByText(JSON.parse(source).info.description, { exact: true }).waitFor()
    await receipt.press('Enter')
    await overview.getByRole('heading', { name: 'About this API' }).waitFor()
    await overview.getByText(JSON.parse(source).info.description, { exact: true }).waitFor()
    await overview.getByRole('link', { name: worker.component }).waitFor()
    await overview.getByRole('link', { name: publisher.component }).waitFor()
    await overview.getByRole('link', { name: broker.component }).waitFor()
    await page.getByRole('tab', { name: 'Try Out' }).waitFor()
    assert.doesNotMatch(await page.locator('body').innerText(), /Some related entities|No deployments/i)
    assert.equal(await overview.locator('pre, input, details, button').count(), 0)
    assert.doesNotMatch(await overview.innerText(), /ReceiptRequested|payments\.receipt|Copy example|Payload schema/)
    await capture(page, 'payment-receipts')
    await overview.getByRole('link', { name: 'View definition' }).click()
    await page.waitForURL(origin + receiptPath + '/definition')
    const definition = page.locator('.osp-message-operation')
    await definition.getByRole('heading', { name: 'AsyncAPI definition' }).waitFor()
    await definition.getByRole('heading', { name: 'Message fields' }).waitFor()
    await definition.getByText('payments.receipt.requested.v1', { exact: true }).waitFor()
    await definition.getByText('requestId', { exact: true }).waitFor()
    assert.equal(await definition.locator('.osp-message-roles, .osp-environment, input').count(), 0)
    await page.context().grantPermissions(['clipboard-read', 'clipboard-write'], { origin })
    await definition.getByRole('button', { name: 'Copy example' }).press('Enter')
    await definition.getByText('Copied.').waitFor()
    assert.deepEqual(JSON.parse(await page.evaluate(() => navigator.clipboard.readText())), example)
    await capture(page, 'payment-definition-built')
    await page.getByText('View source', { exact: true }).click()
    assert.equal(await page.locator('.osp-message-source pre').textContent(), source)
    await page.goBack()
    await overview.getByRole('link', { name: 'Payments', exact: true }).click()
    const owned = page.getByRole('region', { name: 'What this team owns' })
    for (const { component } of [worker, publisher]) {
      await owned.getByRole('link', { name: component, exact: true }).waitFor()
      const file = owned.getByRole('link', { name: 'Source for ' + component, exact: true })
      assert.equal(await file.getAttribute('href'), receiptFile)
    }
    await owned.getByRole('link', { name: 'osp-smoke-api HTTP API' }).waitFor()
    assert.equal(await owned.locator(`a[href="${receiptPath}"]`).count(), 1)
    await owned.locator(`a[href="${receiptPath}"]`).click()
    if (registry.service && registry.api && registry.architecture) {
      for (const service of [worker, publisher]) {
        await overview.getByRole('link', { name: service.component }).click()
        await page.waitForURL(origin + workPath('service', service))
        await page.getByText('This environment has no release binding.').waitFor()
        await page.getByText(service === worker ? 'work()' : 'publish()', { exact: true }).waitFor()
        const card = page.locator('section.osp-card').filter({ has: page.getByRole('heading', { name: 'Source and build' }) })
        await card.locator(`a[href="${receiptRepository}"]`).waitFor()
        await card.locator(`a[href="${receiptFile}"]`).waitFor()
        assert.match(await card.innerText(), /Build\s+Unknown/)
        await page.getByRole('link', { name: 'Architecture', exact: true }).click()
        await page.getByRole('link', { name: broker.component }).waitFor()
        await receipt.click()
      }
    }
    await overview.getByRole('link', { name: worker.component }).waitFor()
    if (registry.service && registry.api) {
      await overview.getByRole('link', { name: broker.component }).click()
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
      await page.getByRole('heading', { name: 'OpenAPI definition' }).waitFor()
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
    await page.getByRole('heading', { name: 'About this API' }).waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /receipt-worker|receipt-queue/)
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
    await page.getByRole('heading', { name: 'About this API' }).waitFor()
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
    const definition = page.getByRole('link', { name: 'View definition' })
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

test('the native message tab posts only the confirmed example through authenticated catalogue discovery', async () => {
  await withBrowser(async page => {
    const state = await compiledPortal(page, 'dist', true)
    state.session = true
    const submitted: Record<string, string>[] = []
    const origins: string[] = []
    const calls: string[] = []
    await page.route(origin + '/api/catalog/osp/receipts/try', async route => {
      const request = route.request()
      if (request.method() !== 'POST' || !request.headers().authorization ||
          !request.headers()['x-osp-receipt-digest']) return route.fulfill({ status: 403 })
      origins.push((await request.allHeaders()).origin)
      submitted.push(request.postDataJSON())
      return route.fulfill({ json: { ...request.postDataJSON(), environment: 'development', status: 'processed', sequence: 7 } })
    })
    page.on('request', request => { if (new URL(request.url()).origin !== origin) calls.push(request.url()) })
    page.on('websocket', socket => calls.push(socket.url()))
    await page.goto(origin + receiptPath)
    await page.getByRole('tab', { name: 'Try Out' }).press('Enter')
    await page.waitForURL(origin + receiptPath + '/try-out')
    const send = page.getByRole('button', { name: 'Send message' })
    await send.waitFor()
    await page.getByText('Development only', { exact: true }).waitFor()
    assert.equal(await page.locator('.osp-message-roles, .osp-message-source, .osp-message-fields').count(), 0)
    const target = page.getByRole('region', { name: 'Development target' })
    const subject = JSON.parse(source).channels.receipts.address
    await target.getByText(subject, { exact: true }).waitFor()
    const content = await page.locator('.osp-message-operation').innerText()
    assert.equal(content.split(subject).length, 2)
    assert.doesNotMatch(content, /Owner|Sends|Receives|receipt-queue|nats:|127\.0\.0\.1|localhost/)
    assert.match(await target.innerText(), /NATS JetStream \(isolated\)/)
    await page.context().grantPermissions(['clipboard-read', 'clipboard-write'], { origin })
    await target.getByRole('button', { name: 'Copy subject' }).press('Enter')
    await target.getByText('Subject copied.', { exact: true }).waitFor()
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), subject)
    assert.equal(submitted.length, 0)
    const requestId = await page.getByLabel('Request ID', { exact: true }).inputValue()
    const paymentId = 'payment-1111111111111111'
    await page.getByLabel('Payment ID', { exact: true }).fill(paymentId)
    assert.equal(submitted.length, 0)
    await send.press('Enter')
    await page.getByRole('heading', { name: 'Processed · Sequence 7' }).waitFor()
    assert.deepEqual(submitted, [{ requestId, paymentId }])
    assert.deepEqual(origins, [origin])
    assert.deepEqual(calls, [])
    await capture(page, 'payment-try-out-built')
    await page.getByRole('link', { name: 'View definition' }).click()
    await page.getByRole('heading', { name: 'Message fields' }).waitFor()
    assert.equal(await page.getByRole('button', { name: 'Send message' }).count(), 0)
    assert.doesNotMatch(await page.locator('body').innerHTML(), new RegExp(requestId + '|Processed · Sequence 7'))
  })
})
