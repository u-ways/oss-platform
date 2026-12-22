import { outcome } from './analysis'
import { recoveryOf } from './canary'
import type { Canary } from './canary'
import { When } from './evidence'
import type { Investigation } from './read'

type Evidence = { canary: Canary, data: Investigation }

export function Recovery({ canary, data }: Evidence) {
  const recovery = recoveryOf(canary, data)
  if (!recovery) return null
  return <div>
    <h3>Canary aborted <When at={canary.progress.abortedAt} /></h3>
    <p>{recovery.restored
      ? 'Stable replicas restored. All desired replicas are ready and no candidate pods remain.'
      : 'Stable recovery unconfirmed. Check stable readiness and any remaining candidate pods.'}</p>
    <p>{recovery.unchanged ? 'The binding is unchanged since the abort.' :
      'A correction to the bound release has not been confirmed.'}</p>
  </div>
}

export function Traffic({ data }: { data: Investigation }) {
  const { traffic } = data
  if (!traffic) return <p>Traffic share unknown. The replica target does not measure requests.</p>
  return <div>
    <strong>{traffic.requests === 0 ? 'No candidate traffic measured' :
      traffic.requests + ' candidate requests'}</strong>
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
    <h3>Candidate analysis · {run?.phase ?? 'Unknown'}</h3>
    {run && <span>{run.name}</span>}
    {metrics?.length ? <>
      {metrics.map(item => <div key={item.metric}>
        <strong>{item.metric}</strong> · {outcome(item)}
        {item.sample?.value !== undefined && <> · Score {item.sample.value}</>}
        {item.sample?.at && <> · <When at={item.sample.at} /></>}
        {item.phase && item.phase !== item.sample?.phase &&
          <div className="osp-muted">Metric phase · {item.phase}</div>}
      </div>)}
      {metrics.some(item => item.metric === 'success-rate' && item.sample?.value === 1) &&
        <p>A score of 1 can also mean an idle candidate or a missing request counter.</p>}
    </> : <p>{run?.phase === 'Pending' ? 'Sample pending.' :
      'No measurements are available for this candidate.'}</p>}
  </section>
}
