import { AnalysisView, Recovery, Traffic } from './AnalysisView'
import { canaryOf } from './canary'
import type { Revision } from './canary'
import { destination, ReleaseLink, Status } from './evidence'
import type { ViewProps } from './evidence'
import { deploymentOf } from './resources'

function RevisionCount({ label, revision }: { label: 'Stable' | 'Candidate', revision?: Revision }) {
  const ready = revision?.ready
  return <div style={{ display: 'grid', gap: '.3rem', alignContent: 'start' }}>
    <strong>{label}</strong>
    <span>{ready === undefined ? 'Readiness unknown' : ready + ' ready'}</span>
    {revision && <code className="osp-muted">{revision.hash}</code>}
    {revision?.fromRollout && <small className="osp-muted">From Rollout status</small>}
    {ready !== undefined && ready > 0 && ready <= 12 &&
      <div aria-hidden="true" style={{ display: 'flex', flexWrap: 'wrap', gap: '.25rem' }}>
        {Array.from({ length: ready }, (_, i) =>
          <span key={i} style={{
            width: '.75rem', height: '.75rem', borderRadius: '.2rem',
            background: label === 'Stable' ? 'var(--osp-success)' : 'var(--osp-accent)',
          }} />)}
      </div>}
  </div>
}

function DiagnosticsLink(props: ViewProps) {
  const href = destination(props, 'diagnostics')
  return href && <a className="osp-button" style={{ justifySelf: 'start' }} href={href}>Open diagnostics</a>
}

export function CanaryView(props: ViewProps) {
  const { data, context } = props
  const deployment = deploymentOf(data.resources)
  if (context.environment !== 'production') {
    return <section className="osp-card osp-stack">
      <h2>Deployment readiness</h2>
      <ReleaseLink {...props} />
      {deployment ? <p>
        <strong>{deployment.name}</strong> · {deployment.ready ?? 'Unknown'} of {deployment.desired ?? 'unknown'} ready
      </p> : <p>Could not verify a single Deployment in {context.environment}.</p>}
      <DiagnosticsLink {...props} />
    </section>
  }
  const canary = data.component?.rolloutService && canaryOf(data.resources)
  if (!canary) {
    return <section className="osp-card osp-stack">
      <h2>Rollout health unknown</h2>
      <ReleaseLink {...props} />
      <p>Could not verify one current Rollout for this release. Check the resource tree and its Deployment reference.</p>
      <DiagnosticsLink {...props} />
    </section>
  }

  const { rollout, progress, stable, candidate } = canary
  const single = progress.current && progress.current === progress.stable
  return <>
    <section className="osp-card osp-stack">
      <div className="osp-row" style={{ justifyContent: 'space-between' }}>
        <div className="osp-row">
          <h2>Rollout {rollout.name}</h2>
          <Status value={progress.phase ?? 'Phase unknown'} />
        </div>
        <ReleaseLink {...props} />
      </div>
      <Recovery canary={canary} data={data} />
      {(progress.step !== undefined || progress.pause) && <div className="osp-row">
        {progress.pause && <strong>{progress.pause}</strong>}
        {progress.step !== undefined && <span>Step {progress.step} of {progress.steps}</span>}
      </div>}
      <div className="osp-grid" style={{
        gridTemplateColumns: 'repeat(auto-fit, minmax(min(100%, 7rem), 1fr))',
        background: 'var(--osp-bg)', padding: '.9rem', borderRadius: 'var(--osp-radius)',
      }}>
        <RevisionCount label="Stable" revision={stable} />
        {single ? <p>No distinct candidate</p> : <RevisionCount label="Candidate" revision={candidate} />}
        <div>
          <strong>Replica target</strong>
          <div>{rollout.desired ?? 'Unknown'} total</div>
          {progress.target !== undefined && <div>{progress.target}% candidate</div>}
        </div>
      </div>
      <Traffic data={data} />
      {deployment?.desired === 0 && <p className="osp-muted">
        The Deployment is parked at zero replicas. It supplies the template for the Rollout’s pods.
      </p>}
      <DiagnosticsLink {...props} />
    </section>
    <AnalysisView canary={canary} data={data} />
  </>
}
