import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { fields, ReadError, type Connection } from '../../platform/portal/access'
import { entry, isReceiptApi, receiptGraph } from '../../platform/portal/catalogue'
import { readMessage } from '../../platform/portal/receipts'
import { receiptDigest } from '../../platform/portal/receiptDigest'
import { newExample, sendReceipt } from '../../platform/portal/receiptRun'
import { directory, observedAt } from './example'
import { broker, publisher, receiptRows, worker } from './receipts'

const source = readFileSync('examples/payments-receipts/asyncapi.yaml', 'utf8')
const value = fields(receiptRows('api', source)[0])
const api = entry(value, 'api')!

test('an unrelated API at the same reference retains its native overview and definition', () => {
  assert.equal(isReceiptApi(value), true)
  const metadata = fields(value.metadata)
  for (const type of ['openapi', 'asyncapi']) {
    const other = {
      ...value, spec: { ...fields(value.spec), type },
      metadata: { ...metadata, labels: { 'openchoreo.io/managed': 'true' } },
    }
    assert.equal(isReceiptApi(other), false)
    const existing = entry(other, 'api')
    assert.equal(existing?.ref, api.ref)
    assert.equal(existing?.message, undefined)
  }
})

test('only the application contract may omit the OpenChoreo management label', () => {
  assert.equal(api.endpoint, undefined)
  assert.equal(api.message?.sender, 'component:team-payments/receipt-publisher')
  assert.doesNotMatch(JSON.stringify(api), /ReceiptRequested|paymentId|requestId/)
  const metadata = fields(value.metadata)
  const annotations = fields(metadata.annotations)
  for (const change of [
    { labels: {} }, { name: 'other' }, { namespace: 'team-delivery' },
    ...[
      { 'openchoreo.io/component': 'receipt-worker' }, { 'openchoreo.io/project': 'delivery' },
      { 'backstage.io/managed-by-location': 'url:other' }, { 'openchoreo.io/endpoint-name': 'http' },
    ].map(extra => ({ annotations: { ...annotations, ...extra } })),
  ]) assert.equal(entry({ ...value, metadata: { ...metadata, ...change } }, 'api'), undefined)
  for (const change of [{ owner: 'group:default/team-platform' }, { type: 'openapi' }]) {
    assert.equal(entry({ ...value, spec: { ...fields(value.spec), ...change } }, 'api'), undefined)
  }
  assert.equal(entry({ ...value, relations: [] }, 'api'), undefined)
  const relations = (value.relations as Record<string, string>[]).map(edge => edge.type === 'apiConsumedBy' ?
    { ...edge, targetRef: 'component:team-payments/osp-smoke-api' } : edge)
  assert.equal(entry({ ...value, relations }, 'api')?.message?.receiver, undefined)
})

test('the selected service must be a matching application role with reciprocal relationships', () => {
  const current = directory()
  const data = receiptRows('component', source).map(row => entry(row, 'component')!)
  current.api = { state: 'ready', observedAt, data: [api] }
  current.component = { state: 'ready', observedAt, data }
  const [sender, receiver, queue] = data
  assert.equal(receiptGraph(current, receiver)?.sender.name, publisher.component)
  assert.equal(receiptGraph(current, sender)?.receiver?.name, worker.component)
  assert.equal(receiptGraph(current)?.broker?.name, broker.component)
  assert.equal(receiptGraph(current, queue), undefined)
  queue.dependencyOf = []
  assert.equal(receiptGraph(current)?.broker, undefined)
  receiver.consumes = []
  assert.equal(receiptGraph(current)?.receiver, undefined)
  assert.equal(receiptGraph(current, receiver), undefined)
  sender.provides = []
  assert.equal(receiptGraph(current), undefined)
})

test('a second read uses the same API, roles and exact reviewed bytes', async () => {
  const signal = new AbortController().signal
  const read = (items: unknown[], pageInfo: unknown = {}) =>
    readMessage(async () => ({ items, pageInfo }), api, signal)
  assert.equal((await read([value])).source, source)
  await assert.rejects(read([value, value]), ReadError)
  await assert.rejects(read([value], { nextCursor: 'more' }), ReadError)
  await assert.rejects(read([value], null), ReadError)
  await assert.rejects(read(receiptRows('api', '£'.repeat(4097))), ReadError)
  await assert.rejects(read(receiptRows('api', source + ' ')), ReadError)
  await assert.rejects(read([{ ...value, relations: (value.relations as unknown[]).slice(0, 2) }]), ReadError)
})

const account = 'user:default/developer'
const signal = new AbortController().signal
function caller(fetch: Connection['fetch']): Connection {
  return { origin: 'https://portal.test', identity: async () => account, discover: async plugin => '/api/' + plugin, fetch }
}

test('the authenticated test uses only the reviewed development operation and validates the acknowledgement', async () => {
  const sample = newExample()
  const sent: { url: string, options: RequestInit }[] = []
  for (const status of ['queued', 'processed', 'duplicate']) {
    const connection = caller(async (url, options) => {
      sent.push({ url, options })
      return Response.json({ ...sample, environment: 'development', status, sequence: 3, extra: 'omitted' })
    })
    assert.deepEqual(await sendReceipt(connection, account, assert.fail, sample, signal), { status, sequence: 3 })
  }
  assert.equal(sent.length, 3)
  for (const { url, options } of sent) {
    assert.equal(url, 'https://portal.test/api/catalog/osp/receipts/try')
    assert.equal(options.method, 'POST')
    assert.equal(options.redirect, 'error')
    assert.equal(options.referrerPolicy, 'origin')
    assert.deepEqual(options.headers, { 'Content-Type': 'application/json', 'X-OSP-Receipt-Digest': receiptDigest })
    assert.equal(options.body, JSON.stringify(sample))
  }
})

test('invalid messages, a changed account, an abort or unsafe discovery prevent any request', async () => {
  const sample = newExample()
  let calls = 0
  let invalidations = 0
  const connection = caller(async () => { calls++; return new Response() })
  const invalidate = () => { invalidations++ }
  for (const body of [{ ...sample, environment: 'production' }, { ...sample, paymentId: 'payment-real' },
    { ...sample, requestId: sample.requestId + ' ' }]) {
    assert.equal((await sendReceipt(connection, account, invalidate, body, signal)).status, 'error')
  }
  await sendReceipt(connection, account, invalidate, sample, AbortSignal.abort())
  await sendReceipt(connection, 'user:default/other', invalidate, sample, signal)
  for (const base of ['https://other.test/api/catalog', '/api/openchoreo', '/api/catalog?target=production']) {
    connection.discover = async () => base
    assert.equal((await sendReceipt(connection, account, invalidate, sample, signal)).status, 'error')
  }
  assert.equal(calls, 0)
  assert.equal(invalidations, 1)
})

test('unknown delivery and rejected sends never reflect server text or report an unrelated success', async () => {
  const sample = newExample()
  const result = { ...sample, environment: 'development', status: 'processed', sequence: 1 }
  for (const change of [{ environment: 'staging' }, { requestId: 'other' }, { paymentId: 'other' }, { sequence: 0 },
    { sequence: 2.1 }, { status: 'success' }]) {
    const connection = caller(async () => Response.json({ ...result, ...change }))
    assert.match(JSON.stringify(await sendReceipt(connection, account, assert.fail, sample, signal)), /Delivery unconfirmed/)
  }
  for (const [code, reason] of [[403, /access/], [409, /conflicts/], [429, /busy/], [504, /unconfirmed/]] as const) {
    const connection = caller(async () => new Response('PRIVATE_MARKER', { status: code }))
    const error = await sendReceipt(connection, account, assert.fail, sample, signal)
    assert.equal(error.status, 'error')
    assert.match(error.message, reason)
    assert.doesNotMatch(error.message, /PRIVATE_MARKER/)
  }
  const offline = caller(async () => { throw new Error('PRIVATE_MARKER') })
  const error = await sendReceipt(offline, account, assert.fail, sample, signal)
  assert.equal(error.status, 'error')
  assert.match(error.message, /unconfirmed/)
  assert.doesNotMatch(error.message, /PRIVATE_MARKER/)
})
