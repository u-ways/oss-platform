import { choice, count, fields, name, one, records, timestamp } from './fields'
import type { Fields } from './fields'

const phases = ['Pending', 'Running', 'Successful', 'Failed', 'Error', 'Inconclusive'] as const
const metrics = ['canary-scraped', 'success-rate'] as const

export function analysisReference(status: Fields) {
  const run = fields(fields(status.canary).currentBackgroundAnalysisRunStatus)
  const id = name(run.name)
  if (id) return { name: id, phase: choice(run.status, phases) }
  return undefined
}

// Prometheus measurements are commonly encoded as a single-element vector.
// Do not display query text, messages, invalid numbers or multi-series results.
function scalar(input: unknown) {
  if (typeof input === 'number' && Number.isFinite(input)) return input
  if (typeof input !== 'string' || input.length > 40) return undefined
  const value = input.startsWith('[') && input.endsWith(']') ? input.slice(1, -1) : input
  if (!/^\d+(\.\d+)?([eE][-+]?\d+)?$/.test(value)) return undefined
  const result = Number(value)
  return Number.isFinite(result) ? result : undefined
}

function measurement(item: Fields) {
  const phase = choice(item.phase, phases)
  const started = timestamp(item.startedAt)
  const at = timestamp(item.finishedAt) ?? started
  const value = phase === 'Failed' || phase === 'Successful' ? scalar(item.value) : undefined
  return { phase, at, started, value }
}

export function analysisStatus(status: Fields) {
  const results = records(status.metricResults)
  return {
    phase: choice(status.phase, phases),
    metrics: metrics.flatMap(metric => {
      const result = one(results.filter(item => item.name === metric && item.dryRun !== true))
      if (!result) return []
      const samples = records(result.measurements).map(measurement)
      // Argo appends samples. Preserve that order if an in-flight one has no
      // timestamp, otherwise use the most recent measurement.
      if (samples.every(item => item.at)) samples.sort((a, b) => a.at!.localeCompare(b.at!))
      const sample = samples.at(-1)
      const phase = choice(result.phase, phases)
      return [{ metric, phase, sample }]
    }),
  }
}

export type Analysis = ReturnType<typeof analysisStatus>
export type Measurement = Analysis['metrics'][number]

export function outcome({ metric, phase, sample }: Measurement) {
  const latest = sample?.phase ?? phase
  if (latest === 'Error') return 'Query error'
  if (latest === 'Failed') return metric === 'canary-scraped' ? 'Scrape failed' : 'Low success rate'
  if (latest === 'Pending' || latest === 'Running') return 'Sample pending'
  if (latest === 'Successful') return 'Passed'
  if (latest === 'Inconclusive') return 'Inconclusive'
  return 'Outcome unknown'
}

export function windowEnd(analysis: Analysis) {
  const rate = analysis.metrics.find(item => item.metric === 'success-rate')?.sample
  if (rate?.phase !== 'Successful' && rate?.phase !== 'Failed') return undefined
  return rate.started ?? rate.at
}

// success-rate uses a one-minute range. Its score of 1 also covers a missing
// series, so only an independently observed count for that exact window qualifies.
export function requestsOf(data: unknown, namespace: string, revision: string, end: string) {
  const raw = fields(data)
  const start = timestamp(raw.windowStart)
  const requests = count(raw.requests)
  if (raw.namespace !== namespace || raw.revision !== revision || !start || timestamp(raw.windowEnd) !== end ||
      Date.parse(end) - Date.parse(start) !== 60_000 || requests === undefined) return undefined
  const total = count(raw.totalRequests)
  if (total !== undefined && total < requests) return undefined
  const share = total !== undefined && total > 0 ? requests / total : undefined
  return { requests, start, end, share }
}
