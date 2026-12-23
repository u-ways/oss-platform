import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import type { PortalProps } from '../../../platform/portal/contract'
import { DiagnosticsView } from '../../../platform/portal/operations/DiagnosticsView'
import { Sources } from '../../../platform/portal/operations/evidence'
import { investigate } from '../../../platform/portal/operations/read'
import { serviceUsage } from '../../../platform/portal/operations/usage'
import { marker, observedAt, pod, reader, ready, responses, scope } from './fixtures'
import { analysisRun, pausedTree } from './production'

const cpu = { timestamp: '2026-12-10T13:10:00Z', value: 0.2, message: marker }
const metrics = ready({ cpuUsage: { cpuUsage: [cpu] } })

test('latest service samples are independent, numeric and within the ten-minute window', () => {
  const usage = serviceUsage({
    cpuUsage: { cpuUsage: [
      { ...cpu, timestamp: observedAt, value: 0 }, cpu,
      { ...cpu, timestamp: '2026-12-10T13:12:01Z' },
    ] },
    memoryUsage: { memoryUsage: [
      { ...cpu, timestamp: '2026-12-10T13:01:59Z' },
      ...[marker, null, NaN, Infinity, '0', -1].map(value => ({ ...cpu, value })),
    ] },
    requests: 20, token: marker,
  }, observedAt)
  assert.deepEqual(usage, { cpu: { at: new Date(observedAt).toISOString(), value: 0 }, memory: undefined })
  assert.equal(serviceUsage({ cpuUsage: { cpuUsage: [cpu, { ...cpu, value: 0 }] } }, observedAt), undefined)
})

test('a single sample identifies the missing series and cannot establish canary traffic', async () => {
  const { host, calls } = reader(responses({ metrics, tree: ready(pausedTree()), analysis: ready(analysisRun()) }))
  const props: PortalProps = { host, context: scope, view: 'diagnostics' }
  const data = await investigate(props, new AbortController().signal)
  assert.ok(data)
  const html = renderToStaticMarkup(<DiagnosticsView {...props} data={data} />)
  assert.match(html, /CPU · 200 mCPU/)
  assert.match(html, /13:10:00 UTC/)
  assert.match(html, /No memory sample/)
  assert.ok(!JSON.stringify(data).includes(marker))
  const result = await investigate({ ...props, view: 'canary' }, new AbortController().signal)
  assert.equal(calls.filter(call => call.source === 'metrics').length, 1)
  assert.equal(result?.traffic, undefined)
  assert.equal(result?.usage, undefined)
})

test('empty, stale, unavailable and denied metrics leave resource evidence intact', async () => {
  for (const [state, label] of [['empty', 'No records'], ['denied', 'Access denied'],
    ['unavailable', 'Unavailable'], ['stale', 'Out of date']] as const) {
    const { host } = reader(responses({ metrics: { state, data: cpu, observedAt } }))
    const data = await investigate({ host, context: scope, view: 'diagnostics' }, new AbortController().signal)
    assert.ok(data)
    assert.equal(data.resources[0]?.uid, pod.uid)
    assert.equal(data.usage, undefined)
    const html = renderToStaticMarkup(<Sources data={data} retry={() => {}} />)
    assert.match(html, /Service metrics/)
    assert.ok(html.includes(label))
  }
})

test('a slow Observer times out independently and a late result cannot replace later evidence', async () => {
  const { host, calls } = reader(responses())
  const read = host.read
  let resolveMetrics: (() => void) | undefined
  host.read = (source, context, signal) => source === 'metrics'
    ? new Promise(resolve => { resolveMetrics = () => resolve(metrics) })
    : read(source, context, signal)
  const data = await investigate({ host, context: scope, view: 'diagnostics' }, new AbortController().signal, 20)
  assert.equal(data?.sources.metrics?.state, 'unavailable')
  assert.equal(calls.find(call => call.source === 'events')?.signal.aborted, false)
  assert.equal(data?.resources[0]?.uid, pod.uid)
  resolveMetrics?.()
  await Promise.resolve()
  assert.equal(data?.usage, undefined)
})
