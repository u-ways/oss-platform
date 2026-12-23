import type { PortalProps, PortalSource } from '../contract'
import type { Investigation } from './read'

export type ViewProps = PortalProps & { data: Investigation }

export function Status({ value }: { value: string }) {
  const colour = ['Healthy', 'Successful', 'Passed'].includes(value) ? 'var(--osp-success)'
    : ['Degraded', 'Failed', 'Error', 'Scrape failed', 'Low success rate', 'Query error'].includes(value)
      ? 'var(--osp-danger)' : value === 'Paused' ? 'var(--osp-warning)' : 'var(--osp-muted)'
  return <span className="osp-status" style={{
    color: colour, border: '1px solid currentColor', borderRadius: '1rem', padding: '.1rem .6rem',
  }}>{value}</span>
}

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
  return <div className="osp-row" style={{ rowGap: '.15rem' }}>
    <span className="osp-muted">Bound release</span>
    {release && href ? <a href={href}>{release}</a> : <span>{release ?? 'Unconfirmed'}</span>}
    {binding?.pending && <span>Waiting for binding reconciliation. Current resources are unconfirmed.</span>}
  </div>
}

export function EvidenceLinks(props: ViewProps & { resource?: string, logsFirst?: boolean }) {
  const order = props.logsFirst ? ['logs', 'events', 'metrics'] as const : ['events', 'logs', 'metrics'] as const
  const links = order.flatMap(view => {
    const href = destination(props, view)
    return href ? [{ view, href, range: new URL(href, 'https://portal.invalid').searchParams.get('timeRange') }] : []
  })
  if (!links.length) return <p className="osp-muted">No scoped events, logs or metrics links are available.</p>
  return <div className="osp-stack" style={{ gap: '.5rem' }}>
    <div className="osp-row">
      {links.map(({ view, href }, index) =>
        <a className={index === 0 ? 'osp-button osp-primary' : 'osp-button'} key={view} href={href}>Open {view}</a>)}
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
  analysis: 'Analysis run', requests: 'Request counter', metrics: 'Service metrics (last 10 minutes)',
}

const states = {
  ready: 'Observed', stale: 'Out of date', unverified: 'No matching evidence verified',
  denied: 'Access denied', unavailable: 'Unavailable', empty: 'No records',
}

export function Sources({ data, retry }: { data: Investigation, retry: () => void }) {
  const sources = (Object.keys(data.sources) as PortalSource[]).map(source => ({
    source: sourceNames[source] ?? source, ...data.sources[source]!,
  }))
  const partial = sources.filter(item => item.state !== 'ready')
  return <section className="osp-card osp-stack" aria-label="Evidence sources">
    {data.pending && <p role="status">Checking {data.pending.map(key => sourceNames[key]).join(', ')}…</p>}
    {partial.length > 0 && <div role="status">
      {partial.map(item => <p key={item.source}><strong>{item.source}</strong> · {states[item.state]}</p>)}
      {partial.some(item => item.state === 'denied') &&
        <p>Check the signed-in account and ask the project owner about access to this resource.</p>}
    </div>}
    <div className="osp-row" style={{ justifyContent: 'space-between' }}>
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
