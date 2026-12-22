import type { PortalProps, PortalSource } from '../contract'
import type { Investigation } from './read'

export type ViewProps = PortalProps & { data: Investigation }

export function When({ at }: { at?: string }) {
  if (!at) return null
  return <time dateTime={at}>{at.slice(0, 10)} {at.slice(11, 19)} UTC</time>
}

// Only activate portal paths built by the host. Never interpolate evidence in a URL.
export function destination({ host, context }: PortalProps, view: Parameters<typeof host.href>[0]) {
  const path = host.href(view, context)
  return path && /^\/(?!\/)/.test(path) && !/[\\\u0000-\u001f]/.test(path) ? path : undefined
}

export function ReleaseLink(props: ViewProps) {
  const { binding } = props.data
  const href = destination(props, 'service')
  const release = binding?.release
  return <div className="osp-row">
    <span className="osp-muted">Bound release</span>
    {release && href ? <a href={href}>{release}</a> : <span>{release ?? 'Unconfirmed'}</span>}
    {binding?.pending && <span>Waiting for binding reconciliation. Current resources are unconfirmed.</span>}
  </div>
}

export function EvidenceLinks(props: ViewProps & { resource?: string }) {
  const links = (['events', 'logs', 'metrics'] as const).flatMap(view => {
    const href = destination(props, view)
    return href ? [{ view, href, range: new URL(href, 'https://portal.invalid').searchParams.get('timeRange') }] : []
  })
  if (!links.length) return <p className="osp-muted">No scoped events, logs or metrics links are available.</p>
  return <div className="osp-stack">
    <div className="osp-row">
      {links.map(({ view, href }) =>
        <a className="osp-button" key={view} href={href}>Open {view}</a>)}
    </div>
    <small className="osp-muted">
      {links.every(link => link.range === '10m')
        ? 'Opens the last 10 minutes. Adjust for earlier evidence. ' : 'Set the time range around the observation. '}
      Filter by {props.resource ?? props.context.component} in {props.context.environment}.
    </small>
  </div>
}

const sourceNames: Partial<Record<PortalSource, string>> = {
  component: 'Component', binding: 'Release binding', tree: 'Resource tree',
  events: 'Resource events', workload: 'Workload', rollout: 'Rollout',
  analysis: 'Analysis run', metrics: 'Request counter',
}

const states = {
  ready: 'Observed', stale: 'Out of date', unverified: 'Could not verify the selection',
  denied: 'Access denied', unavailable: 'Unavailable', empty: 'No records',
}

export function Sources({ data, retry }: { data: Investigation, retry: () => void }) {
  const sources = (Object.keys(data.sources) as PortalSource[]).map(source => ({
    source: sourceNames[source] ?? source, ...data.sources[source]!,
  }))
  const partial = sources.filter(item => item.state !== 'ready')
  return <section className="osp-card osp-stack" aria-label="Evidence sources">
    {data.pending && <p role="status">{sourceNames[data.pending]} · Checking…</p>}
    {partial.length > 0 && <div role="status">
      {partial.map(item => <p key={item.source}><strong>{item.source}</strong> · {states[item.state]}</p>)}
      {partial.some(item => item.state === 'denied') &&
        <p>Check the signed-in account and ask the project owner about access to this resource.</p>}
    </div>}
    <div className="osp-row">
      <details>
        <summary>Sources and observation times</summary>
        <ul>
          {sources.map(item => <li key={item.source}>
            {item.source} · {states[item.state]} <When at={item.observedAt} />
          </li>)}
        </ul>
      </details>
      <button type="button" className="osp-button" onClick={retry}>
        {partial.length ? 'Retry this selection' : 'Refresh evidence'}
      </button>
    </div>
  </section>
}
