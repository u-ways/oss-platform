import type { PortalContext, PortalHost } from '../contract'
import { deployment } from './deployment'
import { events, timeline } from './events'
import type { ServiceEvent } from './events'
import { builds, sourceIdentity } from './github'
import { Actions, Link, Sources, Status, Time, limitation } from './presentation'
import { catalogue, fields } from './source'
import type { Component, Reader } from './source'

export async function history(read: Reader, context: PortalContext, component: Component) {
  const [selected, registered] = await Promise.all([
    deployment(read, context, false),
    read('catalogue', value => catalogue(fields(value), context)),
  ])
  const source = sourceIdentity(component, registered.data, selected.release?.data)
  const { slug, commit } = source
  const [recorded, runs] = await Promise.all([
    read('history', value => events(value, context, slug)),
    slug ? read('builds', value => builds(value, context, slug)) : undefined,
  ])
  const binding = selected.binding.data
  const entries = timeline(recorded.data?.records ?? [], {
    release: binding?.release, commit, authoredAt: selected.release?.data?.authoredAt,
    environment: context.environment, boundAt: binding?.boundAt,
  }, runs?.data ?? [])
  return { selected, registered, recorded, runs, entries, source }
}

function eventLabel(row: ServiceEvent) {
  switch (row.kind) {
    case 'commit': return 'Commit'
    case 'build': return row.runId ? `Build ${row.runId}` : 'Build'
    case 'snapshot': return 'Component snapshot'
    case 'binding': return 'Release binding'
    case 'readiness': return 'Binding readiness'
    case 'promotion': return 'Promotion'
    case 'rollback': return row.automatic === true ? 'Automatic rollback'
      : row.automatic === false ? 'Manual rollback' : 'Rollback'
    case 'target': return 'Production change in Git'
  }
}

function EventDetails({ row, slug, host, context }: {
  row: ServiceEvent, slug?: string, host: PortalHost, context: PortalContext
}) {
  const repo = slug && `https://github.com/${slug}`
  const commit = repo && row.commit ? `${repo}/commit/${row.commit}` : undefined
  const run = repo && row.runId ? `${repo}/actions/runs/${row.runId}` : undefined
  const source = {
    commit: 'Git', build: 'GitHub Actions', binding: 'OpenChoreo',
    snapshot: 'OpenChoreo', readiness: 'OpenChoreo',
    promotion: 'Deployment audit', rollback: 'Rollout event', target: 'Git release record',
  }[row.kind]
  const destination = row.kind === 'promotion' || row.kind === 'rollback'
    ? host.href('events', context) : row.kind !== 'snapshot' && row.release && host.href('compare', context)
  return (
    <li className="osp-card osp-stack">
      <div className="osp-row">
        <strong>{eventLabel(row)}</strong>
        <Status value={row.outcome} />
        <span className="osp-muted" style={{ marginInlineStart: 'auto' }}><Time at={row.at} /></span>
      </div>
      <div className="osp-row">
        <Link href={run}>{source}</Link>
        {row.environment && <span>{row.environment}</span>}
        {row.release && <code>{row.release}</code>}
        {row.commit && <Link href={commit}><code>{row.commit.slice(0, 12)}</code></Link>}
        <span>Actor · {row.actor ?? 'Unknown'}</span>
        {destination && <a href={destination}>{row.kind === 'promotion' || row.kind === 'rollback'
          ? 'Recent events' : 'Compare bindings'}</a>}
      </div>
      {row.kind === 'target' && <p className="osp-muted">This records intent. Deployment needs separate evidence.</p>}
    </li>
  )
}

export function History({ host, data }: {
  host: PortalHost, data: Awaited<ReturnType<typeof history>>
}) {
  const { selected, entries, recorded, runs, registered, source } = data
  const { binding, release, context } = selected
  const gaps = []
  if (recorded.state !== 'ready') gaps.push(`Deployment history · ${limitation(recorded)}`)
  if (recorded.data?.incomplete) gaps.push('Some events could not be verified.')
  if (recorded.data?.records.some(row => row.kind === 'snapshot' || row.kind === 'readiness') &&
      !entries.some(row => row.kind === 'promotion' || row.kind === 'rollback')) {
    gaps.push('Snapshots cover the whole component. Promotion and rollback records are unavailable.')
  }
  if (entries.some(row => !row.actor && ['binding', 'promotion', 'rollback'].includes(row.kind))) {
    gaps.push('Some actions have no recorded actor.')
  }
  if (!source.slug && source.reason) gaps.push(source.reason)
  else if (runs?.state !== 'ready') gaps.push(`Build history · ${limitation(runs)}`)
  if (runs?.data?.some(run => !run.at)) gaps.push('Builds without a timestamp are omitted.')
  if (binding.state !== 'ready' || release?.state !== 'ready') gaps.push('Current release evidence is incomplete.')
  return (
    <>
      <h2>History in {context.environment}</h2>
      <Actions host={host} context={context} links={[['compare', 'Compare releases'], ['service', 'Service overview']]} />
      {gaps.length > 0 && (
        <div role="status" className="osp-muted">
          <strong>History is incomplete</strong>
          <ul>{gaps.map(gap => <li key={gap}>{gap}</li>)}</ul>
        </div>
      )}
      {!entries.length ? <p>No dated events are available for this service.</p> : (
        <ol className="osp-stack" aria-label="Service events, newest first" style={{ paddingInlineStart: 0, listStyle: 'none' }}>
          {entries.map((row, index) => (
            <EventDetails key={`${row.at}-${index}`} row={row} slug={source.slug} host={host} context={context} />
          ))}
        </ol>
      )}
      <Sources rows={[
        ['Deployment history', recorded], ['GitHub Actions', runs], ['Release binding', binding],
        ['Component release', release], ['Catalogue', registered],
      ]} />
    </>
  )
}
