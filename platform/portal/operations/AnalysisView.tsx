import { outcome } from './analysis'
import type { Measurement } from './analysis'
import { recoveryOf } from './canary'
import type { Canary } from './canary'
import { Status, When } from './evidence'
import type { Investigation } from './read'

type Evidence = { canary: Canary, data: Investigation }

function MetricResult({ item }: { item: Measurement }) {
  const result = outcome(item)
  const help = {
    'Scrape failed': 'Check that Prometheus can reach the candidate’s metrics port. At least one target must be up.',
    'Low success rate': 'Compare candidate errors and requests in this minute. The minimum score is 0.95.',
    'Query error': 'Check the metric query and Prometheus availability before judging the candidate.',
    'Sample pending': 'Refresh after the next measurement. Sampling starts after the first minute.',
    'Inconclusive': 'Review this metric before drawing a conclusion about the candidate.',
    'Outcome unknown': 'Check whether the current analysis has reported a measurement.',
    'Passed': undefined,
  }[result]
  const value = item.sample?.value
  return <div className="osp-stack" style={{ gap: '.25rem' }}>
    <div className="osp-row">
      <strong>{item.metric}</strong>
      <Status value={result} />
    </div>
    <div>
      {value !== undefined && <span>{item.metric === 'canary-scraped'
        ? 'Targets up · ' + value : 'Score ' + value}</span>}
      {item.phase && item.phase !== item.sample?.phase &&
        <span className="osp-muted">{value !== undefined && ' · '}Metric phase · {item.phase}</span>}
    </div>
    {item.sample?.at && <small className="osp-muted">Sample · <When at={item.sample.at} /></small>}
    {help && <p>{help}</p>}
  </div>
}

export function Recovery({ canary, data }: Evidence) {
  const recovery = recoveryOf(canary, data)
  if (!recovery) return null
  const remaining = canary.candidate?.pods
  return <div className="osp-stack" style={{
    borderInlineStart: '.25rem solid var(--osp-warning)', paddingInlineStart: '.8rem', gap: '.25rem',
  }}>
    <div className="osp-row">
      <h3>Canary aborted</h3>
      <small className="osp-muted"><When at={canary.progress.abortedAt} /></small>
    </div>
    <p>{recovery.restored
      ? 'Stable replicas restored. All desired replicas are ready and no candidate pods remain.'
      : remaining ? 'Stable recovery unconfirmed. Candidate pods still visible · ' + remaining
        : 'Stable recovery unconfirmed. Check stable readiness and any remaining candidate pods.'}</p>
    <p>{recovery.unchanged ? 'The binding is unchanged since the abort.' :
      'A correction to the bound release has not been confirmed.'}</p>
    {!recovery.unchanged && data.binding?.updated && <small className="osp-muted">
      Last recorded binding change · <When at={data.binding.updated} />
    </small>}
  </div>
}

export function Traffic({ data }: { data: Investigation }) {
  const { traffic } = data
  if (data.pending?.includes('requests')) return <p>Checking candidate requests…</p>
  if (!traffic) return <p>Traffic share unknown. Replica targets do not measure requests.</p>
  return <div>
    <strong>{traffic.requests === 0 ? 'No candidate traffic measured' :
      traffic.requests + (traffic.requests === 1 ? ' candidate request' : ' candidate requests')}</strong>
    {traffic.share === undefined ? ' · Traffic share unknown' :
      ' · ' + (traffic.share * 100).toLocaleString('en-GB', { maximumFractionDigits: 2 }) + '% of measured requests'}
    <div className="osp-muted"><When at={traffic.start} /> to <When at={traffic.end} /></div>
  </div>
}

export function AnalysisView({ canary, data }: Evidence) {
  if (!canary.candidate) return null
  const run = data.analysis ?? canary.progress.analysis
  const metrics = data.analysis?.metrics
  return <section className="osp-card osp-stack">
    <div className="osp-row">
      <h3>Candidate analysis</h3>
      <Status value={run?.phase ?? 'Unknown'} />
      {run && <code className="osp-muted">{run.name}</code>}
    </div>
    {metrics?.length ? <>
      <div className="osp-grid">
        {metrics.map(item => <MetricResult key={item.metric} item={item} />)}
      </div>
      {metrics.some(item => item.metric === 'success-rate' && item.sample?.value === 1) &&
        <p>A score of 1 can also mean an idle candidate or a missing request counter.</p>}
    </> : <p>{data.ambiguousAnalysis
      ? 'Multiple AnalysisRuns match this candidate. Check the Rollout for the current run.'
      : data.pending?.includes('analysis') ? 'Checking analysis…' : run?.phase === 'Pending' ? 'Sample pending.'
        : 'No measurements are available for this candidate.'}</p>}
  </section>
}
