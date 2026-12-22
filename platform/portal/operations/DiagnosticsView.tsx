import { diagnose, remediation } from './diagnostics'
import type { Finding } from './diagnostics'
import { EvidenceLinks, ReleaseLink, When } from './evidence'
import type { ViewProps } from './evidence'

function Observation({ finding }: { finding: Finding }) {
  return <div>
    <strong>{finding.resource}</strong> · <code>{finding.reason}</code>
    {finding.denial?.constraint && <> · <code>{finding.denial.constraint}</code></>}
    {!!finding.count && <> · {finding.count} {finding.count === 1 ? 'warning' : 'warnings'}</>}
    {finding.at && <> · <When at={finding.at} /></>}
  </div>
}

export function DiagnosticsView(props: ViewProps) {
  const { data, context } = props
  const { primary, failures, warnings } = diagnose(data, context)
  const conditions = data.binding?.conditions ?? []
  const constraint = primary?.denial?.constraint
  return <>
    <section className="osp-card osp-stack">
      <h2>{primary?.title ?? 'No current failure identified'}</h2>
      <ReleaseLink {...props} />
      {primary ? <>
        <Observation finding={primary} />
        <p><strong>Next check</strong> · {primary.next}</p>
        {primary.denial && <a href="#osp-admission-guide">How to resolve the denial</a>}
      </> : <p>{data.binding?.ready === 'True' ? 'The binding reports Ready. ' : 'Readiness is unknown. '}
        Check the current resources and recent events before ruling out a problem.</p>}
      <EvidenceLinks {...props} resource={primary?.resource.startsWith('Pod ') ? primary.resource : undefined} />
    </section>
    {primary?.denial && <section className="osp-card" id="osp-admission-guide" tabIndex={-1}>
      <h3>Resolve the denial</h3>
      <p>{constraint ? remediation[constraint] :
        'Find the constraint in the binding status. Ask the project owner to check the rejected release against that policy.'}</p>
    </section>}
    <section className="osp-card osp-stack">
      <h3>Supporting evidence</h3>
      <details>
        <summary>Binding conditions ({conditions.length})</summary>
        {conditions.length ? <ul>
          {conditions.map(condition => <li key={condition.type}>
            {condition.type} · {condition.state} <When at={condition.at} />
          </li>)}
        </ul> : <p>No current condition is available for this binding.</p>}
      </details>
      {failures.length > 0 && <details>
        <summary>Other pod failures ({failures.length})</summary>
        {failures.map(finding => <Observation key={finding.resource + finding.reason} finding={finding} />)}
      </details>}
      {warnings.length > 0 && <details>
        <summary>Other warnings ({warnings.length})</summary>
        <ul>{warnings.map(warning => <li key={warning.pod + warning.reason}>
          {warning.pod} · {warning.reason} × {warning.count} · <When at={warning.at} />
        </li>)}</ul>
      </details>}
      {data.sources.tree?.state === 'ready' && data.resources.length === 0 &&
        <p>No supported resources were visible in the tree.</p>}
    </section>
  </>
}
