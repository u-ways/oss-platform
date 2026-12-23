import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { registry } from '../../platform/portal/available'
import { workPath } from '../../platform/portal/routes'
import { capture, fits, withBrowser } from './browser'
import { partner } from './example'
import { broker, publisher, receiptPath, worker } from './receipts'
import { start } from './siteDriver'

const receipts = readFileSync('examples/payments-receipts/asyncapi.yaml', 'utf8')
const document = JSON.parse(receipts)
const message = document.channels.receipts.messages.ReceiptRequested
const origin = readFileSync('platform/foundation/ports.tsv', 'utf8').split('\n')
  .find(line => line.startsWith('openchoreo\t'))!.split('\t')[7]

test('the local portal origin can inspect and copy the application example with just the keyboard', async () => {
  await withBrowser(async page => {
    const external: string[] = []
    page.on('request', request => { if (new URL(request.url()).origin !== origin) external.push(request.url()) })
    page.on('websocket', socket => external.push(socket.url()))
    await page.setViewportSize({ width: 320, height: 830 })
    await start(page, '/catalog/default/group/team-payments', { receipts, modules: 'installed' })
    await page.evaluate(() => { window.document.body.dataset.themeMode = 'dark' })
    const link = page.getByRole('link', { name: document.info.title })
    await link.waitFor()
    assert.equal(await link.count(), 1)
    assert.equal(await link.getAttribute('href'), receiptPath)
    await link.press('Enter')
    const contract = page.getByRole('region', { name: 'Message contract' })
    await contract.getByText(document.channels.receipts.address, { exact: true }).waitFor()
    const card = await contract.innerText()
    for (const text of ['AsyncAPI ' + document.asyncapi, document.info.version, 'Sends', 'Receives', 'Broker', 'Payments', 'Platform']) {
      assert.ok(card.includes(text), text)
    }
    assert.doesNotMatch(card, /Try Out|password|credential|https?:|nats:/i)
    await contract.locator('summary').press('Space')
    for (const [key, field] of Object.entries(message.payload.properties)) {
      await contract.getByText(key, { exact: true }).waitFor()
      await contract.getByText((field as { pattern: string }).pattern, { exact: true }).waitFor()
    }
    await page.evaluate(() => {
      Object.defineProperty(navigator, 'clipboard', { value: { async writeText(value: string) {
        if (window.document.body.dataset.copied) throw new Error('denied')
        window.document.body.dataset.copied = value
      } } })
    })
    const copy = contract.getByRole('button', { name: 'Copy example' })
    await copy.press('Enter')
    await contract.getByText('Example copied.').waitFor()
    const copied = await page.getAttribute('body', 'data-copied')
    assert.deepEqual(JSON.parse(copied!), message.examples[0].payload)
    await copy.press('Space')
    await contract.getByText(/Clipboard unavailable/).waitFor()
    assert.equal(await page.evaluate(() => window.getSelection()?.toString()), copied)
    await fits(page)
    await capture(page, 'receipts-dark-320')
    await contract.getByRole('link', { name: 'Open definition' }).press('Enter')
    assert.equal(await page.locator('pre').textContent(), receipts)
    await fits(page)
    assert.doesNotMatch(await page.evaluate(() => JSON.stringify([localStorage, sessionStorage, history.state])), /ReceiptRequested|paymentId/)
    assert.deepEqual(external, [])
  }, origin)
})

test('without specialist modules the contract links to the visible native components', async () => {
  await withBrowser(async page => {
    await start(page, receiptPath, { receipts, modules: 'none' })
    for (const item of [publisher, worker, broker]) {
      const service = page.getByRole('link', { name: item.component, exact: true })
      assert.equal(await service.getAttribute('href'), `/catalog/${item.namespace}/component/${item.component}`)
    }
    assert.equal(await page.locator('a[href^="/work"]').count(), 0)
  })
})

if (registry.service && registry.api && registry.architecture) {
  test('the receiver keeps its selected service and environment without a release or HTTP endpoint', async () => {
    await withBrowser(async page => {
      const selection = { ...worker, environment: 'staging' }
      await start(page, workPath('service', selection), { receipts, modules: 'installed' })
      await page.getByText('This environment has no release binding.').waitFor()
      await page.getByText(/Declared receiver for Payment receipts/).waitFor()
      await page.getByRole('link', { name: 'API examples' }).click()
      await page.getByRole('button', { name: 'Copy example' }).waitFor()
      assert.doesNotMatch(await page.locator('body').innerText(), /Try Out|OpenAPI/)
      const receiver = page.getByRole('link', { name: worker.component, exact: true })
      assert.equal(await receiver.getAttribute('href'), workPath('service', selection))
      await receiver.click()
      await page.getByRole('link', { name: 'Architecture' }).click()
      await page.getByRole('link', { name: broker.component }).waitFor()
      await page.getByText(/No runtime relationships could be verified/).waitFor()
      await page.getByRole('link', { name: document.info.title }).click()
      await receiver.click()
      assert.equal(await page.getByLabel('Environment').inputValue(), selection.environment)
    })
  })

  test('service and architecture do not advertise an inaccessible contract or broker', async () => {
    await withBrowser(async page => {
      await start(page, workPath('service', worker), { receipts, modules: 'installed', deny: publisher.component })
      await page.getByText('This environment has no release binding.').waitFor()
      assert.doesNotMatch(await page.locator('body').innerHTML(), /Payment receipts|receipt-queue|receipt-publisher/)
      await page.getByRole('link', { name: 'Architecture' }).click()
      await page.getByText(/No runtime relationships could be verified/).waitFor()
      assert.doesNotMatch(await page.locator('body').innerHTML(), /Payment receipts|receipt-queue|receipt-publisher/)
      await start(page, workPath('architecture', worker), { receipts, modules: 'installed', deny: broker.component })
      await page.getByRole('link', { name: 'Payment receipts' }).waitFor()
      assert.doesNotMatch(await page.locator('body').innerHTML(), /receipt-queue|team-platform/)
    })
  })
}

test('denied components, an unavailable service and a changed identity never expose prior links or payloads', async () => {
  await withBrowser(async page => {
    await start(page, receiptPath, { receipts, deny: worker.component, omit: broker.component })
    await page.getByRole('button', { name: 'Copy example' }).waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /receipt-worker|receipt-queue|team-platform/)
    await start(page, receiptPath + '/definition', { receipts, deny: publisher.component })
    await page.getByText(/Access denied/).waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /requestId|receipt-worker|receipt-publisher/)
    await start(page, receiptPath, { receipts, delay: 300 })
    await page.waitForFunction(() => window.requests.some(url => url.includes('spec.definition')))
    await page.evaluate(() => window.changeUser('second'))
    await page.getByText(/This message is unavailable/).waitFor()
    await page.waitForTimeout(340)
    assert.doesNotMatch(await page.locator('body').innerHTML(), /payments|receipt|requestId/i)
    await start(page, receiptPath, { receipts, delay: 300 })
    await page.waitForFunction(() => window.requests.some(url => url.includes('spec.definition')))
    await page.evaluate(to => window.visit(to), workPath('service', partner))
    await page.getByText('team-delivery · staging · ready').waitFor()
    await page.waitForTimeout(340)
    assert.doesNotMatch(await page.locator('body').innerHTML(), /payments|receipt|requestId/i)
  })
})

test('changed catalogue bytes cannot inject a new example or an external reference into the page', async () => {
  await withBrowser(async page => {
    const changed = receipts.replace('paymentId', 'PRIVATE_MARKER').replace('#/channels', 'https://example.invalid/channels')
    await start(page, receiptPath, { receipts: changed })
    await page.getByText(/Unable to load the message definition/).waitFor()
    assert.doesNotMatch(await page.locator('body').innerHTML(), /PRIVATE_MARKER|example.invalid|Copy example/)
  })
})
