import type { ReactNode } from 'react'
import type { PortalContext, PortalHost } from '../contract'
import type { Deployment } from './deployment'
import type { Reading } from './source'

export function limitation(reading?: Reading<unknown>): string {
  switch (reading?.state) {
    case 'denied': return 'Access denied'
    case 'empty': return 'No record'
    case 'mismatch': return 'Unverified record'
    case 'stale': return 'Last known data'
    case 'ready': return 'Available'
    default: return 'Unavailable'
  }
}

export function Time({ at }: { at: string }) {
  return <time dateTime={at}>{at.slice(0, 10)} {at.slice(11, 19)} UTC</time>
}

export function Status({ value, label }: { value: string, label?: string }) {
  const colour = ['Healthy', 'Ready', 'Passed', 'Succeeded', 'Recovered'].includes(value) ? 'success'
    : ['Not ready', 'Degraded', 'Failed'].includes(value) ? 'danger'
    : ['Progressing', 'Suspended', 'Paused', 'In progress'].includes(value) ? 'warning' : 'muted'
  return <span className="osp-status" style={{ color: `var(--osp-${colour})` }}>{label && `${label} · `}{value}</span>
}

export function DeploymentStatus({ item }: { item: Deployment }) {
  const production = item.context.environment === 'production' && item.binding.data?.release
  return (
    <>
      <Status value={item.health} label={production ? 'Rollout' : undefined} />
      {production && item.binding.data?.health === 'Not ready' && (
        <Status value="Not ready" label="Binding" />
      )}
    </>
  )
}

type Observation = [string, Reading<unknown> | undefined]

export function Sources({ rows }: { rows: Observation[] }) {
  const stale = rows.some(([, result]) => result?.state === 'stale')
  return (
    <details className="osp-sources">
      <summary>Sources{stale && ' · Includes last known data'}</summary>
      <ul>
        {rows.map(([label, result]) => result && (
          <li key={label}>
            {label} · {limitation(result)}{result.observedAt && <> · Observed <Time at={result.observedAt} /></>}
          </li>
        ))}
      </ul>
    </details>
  )
}

export function Facts({ rows }: { rows: [string, ReactNode][] }) {
  return (
    <dl className="osp-facts">
      {rows.map(([label, value]) => (
        <div key={label}>
          <dt className="osp-muted">{label}</dt>
          <dd>{value}</dd>
        </div>
      ))}
    </dl>
  )
}

export function Link({ href, children }: { href?: string, children: ReactNode }) {
  return href ? <a href={href}>{children}</a> : <>{children}</>
}

export function Actions({ host, context, links }: {
  host: PortalHost
  context: PortalContext
  links: (readonly [Parameters<PortalHost['href']>[0], string])[]
}) {
  const available = links.flatMap(([view, label]) => {
    const href = host.href(view, context)
    return href ? [{ label, href }] : []
  })
  if (!available.length) return null
  return (
    <div className="osp-row">
      {available.map(({ label, href }, index) => (
        <a className={index === 0 ? 'osp-button osp-primary' : 'osp-button'} href={href} key={label}>{label}</a>
      ))}
    </div>
  )
}
