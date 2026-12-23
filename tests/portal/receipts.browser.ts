import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { registry } from '../../platform/portal/available'
import { workPath } from '../../platform/portal/routes'
import { capture, fits, withBrowser } from './browser'
import { partner } from './example'
import { broker, publisher, receiptFile, receiptPath, receiptRepository, worker } from './receipts'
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
    const overview = page.getByRole('region', { name: 'Message overview' })
    await overview.getByRole('heading', { name: 'About this API' }).waitFor()
    const card = await overview.innerText()
    for (const text of [document.info.description, 'Owner', 'Sends', 'Receives', 'Broker', 'Payments', 'Platform']) {
      assert.ok(card.includes(text), text)
    }
    assert.doesNotMatch(card, /ReceiptRequested|payments\.receipt|schema|requestId|password|credential|https?:|nats:/i)
    assert.equal(await overview.locator('pre, input, details, button').count(), 0)
    assert.equal(await overview.getByRole('link', { name: 'Try out in development' }).getAttribute('href'), receiptPath + '/try-out')
    await fits(page)
    await capture(page, 'receipts-overview-dark-320')
    await overview.getByRole('link', { name: 'View definition' }).press('Enter')
    const contract = page.locator('.osp-message-operation')
    await contract.getByText(document.channels.receipts.address, { exact: true }).waitFor()
    const definition = await contract.innerText()
    for (const text of ['AsyncAPI ' + document.asyncapi, document.info.version, 'Message fields', 'Example payload']) {
      assert.ok(definition.includes(text), text)
    }
    assert.equal(definition.includes(document.info.description), false)
    assert.doesNotMatch(definition, /Sends|Receives|Broker|Owner|Development only|Send message/)
    assert.equal(await contract.locator('.osp-message-roles, .osp-environment, input').count(), 0)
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
    await contract.getByText('Copied.').waitFor()
    const copied = await page.getAttribute('body', 'data-copied')
    assert.deepEqual(JSON.parse(copied!), message.examples[0].payload)
    await copy.press('Space')
    await contract.getByText(/use your copy shortcut/).waitFor()
    assert.equal(await page.evaluate(() => window.getSelection()?.toString()), copied)
    await fits(page)
    await capture(page, 'receipts-dark-320')
    const raw = page.locator('.osp-message-source pre')
    assert.equal(await raw.isVisible(), false)
    await page.getByText('View source', { exact: true }).press('Enter')
    assert.equal(await raw.textContent(), receipts)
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

test('the team links to source only for a verified service with matching repository evidence', async () => {
  await withBrowser(async page => {
    const team = '/catalog/default/group/team-payments'
    const owned = page.getByRole('region', { name: 'What this team owns' })
    const source = (name: string) => owned.getByRole('link', { name: 'Source for ' + name, exact: true })
    await page.setViewportSize({ width: 320, height: 820 })
    await start(page, team, { receipts, modules: 'none' })
    for (const { component } of [publisher, worker]) {
      const link = source(component)
      assert.equal(await link.getAttribute('href'), receiptFile)
      assert.equal(await link.innerText(), 'Source')
      assert.match(await link.getAttribute('rel') ?? '', /noreferrer/)
    }
    assert.equal(await owned.getByRole('link', { name: /^Source for / }).count(), 2)
    await fits(page)
    await capture(page, 'receipt-team-source-narrow')
    await start(page, team, { receipts, deny: worker.component })
    await owned.getByText(/Access denied/).waitFor()
    assert.equal(await source(publisher.component).getAttribute('href'), receiptFile)
    assert.doesNotMatch(await owned.innerHTML(), /receipt-worker/)
    await start(page, team, { receipts, omit: 'matching-repository' })
    await owned.getByRole('link', { name: worker.component, exact: true }).waitFor()
    assert.equal(await source(worker.component).count(), 0)
    assert.equal(await source(publisher.component).getAttribute('href'), receiptFile)
  })
})

if (registry.service) {
  test('unbound clients share a source file and identify their own entry point without implying a build', async () => {
    await withBrowser(async page => {
      const source = page.locator('section.osp-card').filter({ has: page.getByRole('heading', { name: 'Source and build' }) })
      for (const client of [publisher, worker]) {
        await start(page, workPath('service', client), { receipts, modules: 'installed' })
        await page.getByText('This environment has no release binding.').waitFor()
        await page.getByText(client === publisher ? 'publish()' : 'work()', { exact: true }).waitFor()
        assert.equal(await source.getByRole('link', { name: 'u-ways/oss-platform', exact: true }).getAttribute('href'), receiptRepository)
        const file = source.getByRole('link', { name: 'examples/payments-receipts/receipt.py', exact: true })
        assert.equal(await file.getAttribute('href'), receiptFile)
        assert.match(await source.innerText(), /Build\s+Unknown/)
        assert.equal(await source.locator('a[href*="/commit/"], a[href*="/actions/runs/"]').count(), 0)
        await capture(page, client.component + '-source')
      }
      await start(page, workPath('service', worker), { receipts, modules: 'installed', omit: 'matching-repository' })
      await source.getByText(/repositories disagree/).waitFor()
      assert.equal(await source.locator('a[href*="github.com"]').count(), 0)
    })
  })
}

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
    await page.getByRole('heading', { name: 'About this API' }).waitFor()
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

test('the isolated development target identifies the reviewed subject and copies it without sending', async () => {
  await withBrowser(async page => {
    await page.setViewportSize({ width: 320, height: 820 })
    await start(page, receiptPath + '/try-out?environment=production&subject=other.topic', { receipts })
    const target = page.getByRole('region', { name: 'Development target' })
    const subject = document.channels.receipts.address
    await target.getByText(subject, { exact: true }).waitFor()
    const description = await target.innerText()
    for (const fact of [/\bSubject\b/, /Broker\s+NATS JetStream \(isolated\)/, /Stream\s+TRY\b/,
      /Consumer\s+RUN\b/, /Acknowledgement\s+Explicit after processing/]) assert.match(description, fact)
    const content = await page.locator('body').innerText()
    assert.equal(content.split(subject).length, 2)
    assert.doesNotMatch(content, /\bRECEIPTS\b|\bWORKER\b/)
    assert.doesNotMatch(content, /receipt-queue|other\.topic|production|nats:|localhost|127\.0\.0\.1|:4222|password|credential/i)
    assert.equal(await target.locator('input, select, a[href]').count(), 0)
    await page.context().grantPermissions(['clipboard-read', 'clipboard-write'], { origin })
    const before = await page.evaluate(() => window.requests)
    await target.getByRole('button', { name: 'Copy subject' }).press('Enter')
    await target.getByText('Subject copied.', { exact: true }).waitFor()
    assert.equal(await page.evaluate(() => navigator.clipboard.readText()), subject)
    assert.deepEqual(await page.evaluate(() => window.requests), before)
    assert.equal(before.some(url => url.endsWith('/osp/receipts/try')), false)
    await fits(page)
    await capture(page, 'receipt-target-narrow')
  }, origin)
})

test('a discussion starts with a valid example, a preview and an explicit development-only send', async () => {
  await withBrowser(async page => {
    await start(page, receiptPath + '/definition', { receipts, delay: 140 })
    await page.getByRole('heading', { name: 'Message fields' }).waitFor()
    await capture(page, 'receipt-definition')
    await page.getByRole('link', { name: 'Try out in development' }).press('Enter')
    const request = page.getByLabel('Request ID', { exact: true })
    const payment = page.getByLabel('Payment ID', { exact: true })
    const send = page.getByRole('button', { name: 'Send message' })
    const reset = page.getByRole('button', { name: 'New example' })
    const requests = () => page.evaluate(() => window.requests.filter(url => url.endsWith('/osp/receipts/try')))
    const initial = await request.inputValue()
    assert.match(initial, /^receipt-[a-f0-9]{16}$/)
    await page.getByText('Development only', { exact: true }).waitFor()
    assert.equal(await page.getByRole('combobox').count(), 0)
    assert.equal(await page.locator('.osp-message-roles, .osp-message-source, .osp-message-fields').count(), 0)
    assert.doesNotMatch(await page.locator('body').innerText(), /Owner|Sends|Receives|Message fields|Example payload|View source/)
    await capture(page, 'receipt-compose')
    await payment.fill('real-payment')
    assert.equal(await send.isDisabled(), true)
    assert.equal(await payment.getAttribute('aria-invalid'), 'true')
    assert.equal(await page.getByRole('button', { name: 'Copy example' }).count(), 0)
    await reset.click()
    assert.notEqual(await request.inputValue(), initial)
    await request.fill('receipt-0011223344556677')
    await payment.fill('payment-fedcba0987654321')
    await page.context().grantPermissions(['clipboard-read', 'clipboard-write'], { origin })
    await page.getByRole('button', { name: 'Copy example' }).click()
    await page.getByText('Copied.').waitFor()
    const copy = async () => JSON.parse(await page.evaluate(() => navigator.clipboard.readText()))
    const sample = { requestId: await request.inputValue(), paymentId: await payment.inputValue() }
    assert.deepEqual(await copy(), sample)
    assert.deepEqual(await requests(), [])
    await send.evaluate(button => { (button as HTMLElement).click(); (button as HTMLElement).click() })
    assert.equal(await reset.isDisabled(), true)
    await page.getByRole('heading', { name: 'Processed · Sequence 17' }).waitFor()
    assert.deepEqual(await requests(), [origin + '/api/catalog/osp/receipts/try'])
    assert.equal(await send.isDisabled(), true)
    assert.deepEqual(await copy(), sample)
    await page.getByRole('button', { name: 'Copy result' }).press('Enter')
    await page.getByText('Copied.').waitFor()
    assert.deepEqual(await copy(), { ...sample, status: 'processed', sequence: 17,
      version: document.info.version, channel: document.channels.receipts.address, environment: 'development' })
    await page.evaluate(() => { window.document.body.dataset.themeMode = 'dark' })
    await capture(page, 'receipt-result')
    assert.doesNotMatch(await page.evaluate(() => JSON.stringify([location.href, localStorage, sessionStorage, history.state])),
      /receipt-0011223344556677|payment-fedcba0987654321/)
    await page.setViewportSize({ width: 320, height: 820 })
    await fits(page)
    await capture(page, 'receipt-result-narrow')
    await reset.click()
    assert.equal(await page.getByRole('region', { name: 'Run result' }).count(), 0)
    await fits(page)
  }, origin)
})

test('an unavailable runner still allows local validation and does not retry automatically', async () => {
  await withBrowser(async page => {
    await start(page, receiptPath + '/try-out?environment=production', { receipts, unavailable: 'try' })
    await page.getByText('Development only', { exact: true }).waitFor()
    await page.getByRole('button', { name: 'Send message' }).click()
    await page.getByRole('alert').filter({ hasText: 'Delivery is unconfirmed' }).waitFor()
    assert.equal(await page.getByRole('button', { name: 'Copy result' }).count(), 0)
    await page.getByLabel('Payment ID', { exact: true }).fill('bad')
    assert.equal(await page.getByRole('button', { name: 'Send message' }).isDisabled(), true)
    assert.equal(await page.getByRole('alert').count(), 0)
    assert.equal(await page.evaluate(() => window.requests.filter(url => url.endsWith('/osp/receipts/try')).length), 1)
  })
})

test('a delayed result is discarded after an account switch', async () => {
  await withBrowser(async page => {
    await start(page, receiptPath + '/try-out', { receipts, delay: 250 })
    const id = await page.getByLabel('Request ID', { exact: true }).inputValue()
    await page.getByRole('button', { name: 'Send message' }).click()
    await page.waitForFunction(() => window.requests.some(url => url.endsWith('/osp/receipts/try')))
    await page.evaluate(() => window.changeUser('second'))
    await page.getByText(/This message is unavailable/).waitFor()
    await page.waitForTimeout(300)
    assert.doesNotMatch(await page.locator('body').innerText(), /Sequence|Processed|Payment ID|Send message/)
    assert.equal((await page.locator('body').innerHTML()).includes(id), false)
  })
})

test('returning from chat restores a valid example and completed result only after fresh access checks', async () => {
  await withBrowser(async page => {
    await start(page, receiptPath + '/try-out', { receipts })
    const request = page.getByLabel('Request ID', { exact: true })
    const payment = page.getByLabel('Payment ID', { exact: true })
    const result = page.getByRole('heading', { name: 'Processed · Sequence 17' })
    const id = await request.inputValue()
    await payment.fill('payment-0011223344556677')
    const resume = async () => {
      await page.evaluate(() => {
        window.requests = window.requests.filter(url => url.endsWith('/osp/receipts/try'))
        window.scenario.delay = 160
        window.document.dispatchEvent(new Event('visibilitychange'))
      })
      await page.waitForFunction(() => window.requests.some(url => url.includes('spec.definition')))
      assert.equal(await request.count(), 0)
      assert.equal(await result.count(), 0)
      assert.equal(await request.inputValue(), id)
      assert.equal(await payment.inputValue(), 'payment-0011223344556677')
    }
    await resume()
    await page.getByRole('button', { name: 'Send message' }).click()
    await result.waitFor()
    await resume()
    await result.waitFor()
    assert.equal(await page.getByRole('button', { name: 'Send message' }).isDisabled(), true)
    assert.equal(await page.evaluate(() => window.requests.filter(url => url.endsWith('/osp/receipts/try')).length), 1)
    assert.doesNotMatch(await page.evaluate(() => JSON.stringify([window.requests, localStorage, sessionStorage,
      location.href, history.state])), new RegExp(id + '|payment-0011223344556677|Sequence 17'))
    await page.evaluate(() => window.changeUser('second'))
    await page.getByText(/This message is unavailable/).waitFor()
    assert.equal((await page.locator('body').innerHTML()).includes(id), false)
    await page.evaluate(() => window.changeUser('developer'))
    assert.notEqual(await request.inputValue(), id)
    assert.equal(await result.count(), 0)
  })
})

test('an interrupted run stays unconfirmed on return and the request is never replayed', async () => {
  await withBrowser(async page => {
    await start(page, receiptPath + '/try-out', { receipts, delay: 350 })
    const request = page.getByLabel('Request ID', { exact: true })
    const id = await request.inputValue()
    await page.getByRole('button', { name: 'Send message' }).click()
    await page.waitForFunction(() => window.requests.some(url => url.endsWith('/osp/receipts/try')))
    await page.evaluate(() => window.document.dispatchEvent(new Event('visibilitychange')))
    await page.getByRole('alert').filter({ hasText: 'Delivery unconfirmed' }).waitFor()
    assert.equal(await request.inputValue(), id)
    assert.equal(await page.getByRole('button', { name: 'Copy result' }).count(), 0)
    assert.equal(await page.evaluate(() => window.requests.filter(url => url.endsWith('/osp/receipts/try')).length), 1)
    await page.getByRole('link', { name: 'View definition' }).click()
    await page.getByRole('link', { name: 'Try out in development' }).click()
    assert.notEqual(await request.inputValue(), id)
    assert.equal(await page.getByRole('alert').filter({ hasText: 'Delivery unconfirmed' }).count(), 0)
  })
})

test('invalid input and a revoked publisher cannot be restored from the receipt draft', async () => {
  await withBrowser(async page => {
    await start(page, receiptPath + '/try-out', { receipts })
    const request = page.getByLabel('Request ID', { exact: true })
    await request.fill('invalid-draft')
    await page.getByText('Check the highlighted fields.').waitFor()
    await page.evaluate(() => window.document.dispatchEvent(new Event('visibilitychange')))
    await page.getByText('Valid payload').waitFor()
    const id = await request.inputValue()
    assert.match(id, /^receipt-[0-9a-f]{16}$/)
    await page.evaluate(name => {
      window.scenario.deny = name
      window.document.dispatchEvent(new Event('visibilitychange'))
    }, publisher.component)
    await page.getByText(/Access denied/).waitFor()
    assert.equal((await page.locator('body').innerHTML()).includes(id), false)
    assert.equal(await page.getByRole('button', { name: 'Send message' }).count(), 0)
  })
})
