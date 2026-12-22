import assert from 'node:assert/strict'
import { test } from 'node:test'
import {
  analysisStatus, outcome, requestsOf, windowEnd,
} from '../../../platform/portal/operations/analysis'
import { marker, runtime } from './fixtures'
import { candidate, stable } from './production'

const sample = {
  phase: 'Successful', startedAt: '2026-12-10T13:10:00Z', finishedAt: '2026-12-10T13:10:01Z',
  message: marker, value: '[1]',
}
const raw = {
  namespace: runtime, revision: candidate, requests: 0,
  windowStart: '2026-12-10T13:09:00Z', windowEnd: sample.startedAt,
}

function run(metric: string, phase: string, value?: string) {
  return analysisStatus({
    phase: 'Running', message: marker,
    metricResults: [
      { name: metric, phase: 'Running', measurements: [
        { ...sample, phase, value },
        { ...sample, finishedAt: '2026-12-10T13:09:01Z', startedAt: '2026-12-10T13:09:00Z' },
      ] },
      { name: marker, phase: marker },
    ],
  })
}

test('reported phase, latest sample time and outcome stay separate', () => {
  for (const [metric, phase, value, expected] of [
    ['canary-scraped', 'Failed', '[0]', 'Scrape failed'],
    ['success-rate', 'Failed', '[0.42]', 'Low success rate'],
    ['success-rate', 'Error', marker, 'Query error'],
    ['success-rate', 'Pending', marker, 'Sample pending'],
    ['canary-scraped', 'Successful', '[1]', 'Passed'],
  ]) {
    const analysis = run(metric, phase, value)
    assert.equal(analysis.phase, 'Running')
    assert.equal(analysis.metrics.length, 1)
    const current = analysis.metrics[0]
    assert.equal(current.phase, 'Running')
    assert.equal(current.sample?.at, '2026-12-10T13:10:01.000Z')
    assert.equal(outcome(current), expected)
    assert.ok(!JSON.stringify(analysis).includes(marker))
  }
  assert.equal(run('success-rate', 'Failed', '[0.42]').metrics[0].sample?.value, 0.42)
  for (const value of ['NaN', 'Infinity', '1,2', '[1, 0]', marker, '1e999']) {
    assert.equal(run('success-rate', 'Successful', value).metrics[0].sample?.value, undefined)
  }
})

test('an idle canary needs its own matching counter, and a passing score cannot substitute for one', () => {
  const end = windowEnd(run('success-rate', 'Successful', '[1]'))
  assert.ok(end)
  assert.equal(requestsOf(raw, runtime, candidate, end)?.requests, 0)
  for (const change of [{ requests: undefined }, { requests: -1 }, { requests: null },
    { revision: stable }, { namespace: 'other' }, { windowStart: '2026-12-10T13:00:00Z' },
    { windowEnd: '2026-12-10T13:10:15Z' }]) {
    assert.equal(requestsOf({ ...raw, ...change }, runtime, candidate, end), undefined)
  }
  assert.equal(requestsOf({ ...raw, requests: 10 }, runtime, candidate, end)?.share, undefined)
  assert.equal(requestsOf({ ...raw, requests: 10, totalRequests: 50 }, runtime, candidate, end)?.share, 0.2)
  assert.equal(requestsOf({ ...raw, requests: 10, totalRequests: 5 }, runtime, candidate, end), undefined)
  assert.equal(windowEnd(run('success-rate', 'Error')), undefined)
  assert.equal(windowEnd(run('canary-scraped', 'Successful', '1')), undefined)
})

test('a pending sample without a timestamp cannot reuse an earlier successful measurement', () => {
  const pending = analysisStatus({ metricResults: [{
    name: 'success-rate', phase: 'Running', measurements: [sample, { phase: 'Pending' }],
  }] })
  assert.equal(outcome(pending.metrics[0]), 'Sample pending')
  assert.equal(windowEnd(pending), undefined)
  assert.equal(requestsOf({ ...raw, totalRequests: 0 }, runtime, candidate, new Date(sample.startedAt).toISOString())?.share,
    undefined)
})
