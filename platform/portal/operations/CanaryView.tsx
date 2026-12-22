import { AnalysisView, Recovery, Traffic } from './AnalysisView'
import { canaryOf } from './canary'
import type { Revision } from './canary'
import { destination, ReleaseLink } from './evidence'
import type { ViewProps } from './evidence'
import { deploymentOf } from './resources'

function RevisionCount({ label, revision }: { label: string, revision?: Revision }) {
  const ready = revision?.ready
  return <div>
    <strong>{label}</strong>
    <div>{ready === undefined ? 'Readiness unknown' : ready + ' ready'}</div>
    {revision && <code className="osp-muted">{revision.hash}</code>}
  </div>
}

function DiagnosticsLink(props: ViewProps) {
  const href = destination(props, 'diagnostics')
  return href && <a className="osp-button" href={href}>Open diagnostics</a>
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
      <p>Could not verify one current Rollout referencing this Deployment. Check the resource tree and its workload reference.</p>
      <DiagnosticsLink {...props} />
    </section>
  }

  const { rollout, progress, stable, candidate } = canary
  const single = progress.current && progress.current === progress.stable
  return <>
  <section className="osp-card osp-stack">
    <h2>Rollout · {progress.phase ?? 'Phase unknown'}</h2>
    <ReleaseLink {...props} />
    <Recovery canary={canary} data={data} />
    <div className="osp-row">
      <strong>{rollout.name}</strong>
      {progress.step !== undefined && <span>Step {progress.step} of {progress.steps}</span>}
      {progress.pause && <span className="osp-status">{progress.pause}</span>}
    </div>
    <div className="osp-grid">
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
      The Deployment is parked at zero replicas. It supplies the pod template. The Rollout manages the running pods.
    </p>}
    <DiagnosticsLink {...props} />
  </section>
  <AnalysisView canary={canary} data={data} />
  </>
}
