import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { fields, ReadError } from '../../platform/portal/access'
import { entry, isReceiptApi, receiptGraph } from '../../platform/portal/catalogue'
import { readMessage } from '../../platform/portal/receipts'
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
