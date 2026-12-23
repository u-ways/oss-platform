import { fields, records, timestamp } from './fields'

// Observer samples describe the whole service. They carry neither a release
// identity nor a pod revision, so never use them as candidate measurements.
export function serviceUsage(value: unknown, observedAt: string) {
  const end = Date.parse(observedAt)
  const start = end - 10 * 60_000
  function latest(key: 'cpuUsage' | 'memoryUsage') {
    const series = fields(fields(value)[key])[key]
    let sample: { at: string, value: number } | undefined
    let conflict = false
    for (const point of records(series)) {
      const at = timestamp(point.timestamp)
      const n = point.value
      if (!at || Date.parse(at) < start || Date.parse(at) > end ||
          typeof n !== 'number' || !Number.isFinite(n) || n < 0 || n > Number.MAX_SAFE_INTEGER) continue
      if (!sample || at > sample.at) {
        sample = { at, value: n }
        conflict = false
      } else if (at === sample.at && n !== sample.value) conflict = true
    }
    return conflict ? undefined : sample
  }
  const cpu = latest('cpuUsage')
  const memory = latest('memoryUsage')
  return cpu || memory ? { cpu, memory } : undefined
}
