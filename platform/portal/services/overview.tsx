import type { ReactNode } from 'react'
import type { PortalContext, PortalHost } from '../contract'
import { sourceFile } from '../monorepo'
import { deployment } from './deployment'
import { builds, sourceIdentity } from './github'
import { Actions, DeploymentStatus, Facts, Link, Sources, limitation } from './presentation'
import { catalogue, fields, groupOwner } from './source'
import type { Component, Reader, Reading } from './source'

export async function overview(read: Reader, context: PortalContext, component: Component) {
  const [registered, selected] = await Promise.all([
    read('catalogue', data => catalogue(fields(data), context)),
    deployment(read, context),
  ])
  const owner = groupOwner(component, registered.data)
  const source = sourceIdentity(component, registered.data, selected.release?.data)
  const { slug, commit } = source
  const runs = slug && commit && selected.binding.state === 'ready' && selected.binding.data?.serving &&
    selected.release?.state === 'ready' && selected.release.data?.image
    ? await read('builds', data => builds(data, context, slug, commit)) : undefined
  return { registered, selected, owner, source, runs }
}

type OverviewData = Awaited<ReturnType<typeof overview>>

export function Overview({ host, component, data }: {
  host: PortalHost
  component: Reading<Component>
  data: OverviewData
}) {
  const { registered, selected, owner, source, runs } = data
  const { context, health, binding, release, rollout } = selected
  const production = context.environment === 'production'
  const repository = source.slug && `https://github.com/${source.slug}`
  const file = source.slug && component.state === 'ready' &&
    sourceFile(component.data?.repository, component.data?.location, registered.data?.repository)
  const sourceRows: [string, ReactNode][] = file
    ? [['Source on main', <a href={file.href} target="_blank" rel="noopener noreferrer">{file.path}</a>]] : []
  const run = runs?.state === 'ready' ? runs.data?.[0] : undefined
  const commit = release?.data?.commit
  const problem = binding.data?.health === 'Not ready' || ['Not ready', 'Degraded', 'Paused', 'Suspended'].includes(health)
  const stale = [component, registered, binding, release, rollout, runs].some(item => item?.state === 'stale')
  const canary = production && host.href('canary', context)
  const diagnostics = !problem && host.href('diagnostics', context)
  const image = release?.data?.image
  const imageLabel = image?.replace(/([:@])([a-f0-9]{12})[a-f0-9]{28,52}$/i, '$1$2…')
  const bound = binding.data?.release

  return (
    <>
      <div className="osp-row">
        <h2>Deployment in {context.environment}</h2>
        <DeploymentStatus item={selected} />
      </div>
      {stale && <p role="status">Some details are from a previous observation. Check the sources below.</p>}
      {binding.state === 'empty' ? <p>This environment has no release binding.</p>
        : !binding.data ? <p>Release binding · {limitation(binding)}</p>
        : !binding.data.reconciled ? <p>The binding has no current confirmation.</p>
        : production && health === 'Unknown' && <p>Production health needs a current Rollout observation.</p>}
      <Actions host={host} context={context} links={[
        ...(problem ? [['diagnostics', 'Investigate'] as const] : []),
        ...(bound ? [['api', 'View API'] as const] : []),
        ['compare', 'Compare releases'], ['history', 'View history'],
        ...(!bound ? [['api', 'View API'] as const] : []),
      ]} />
      <div className="osp-grid">
        {binding.data && <section className="osp-card osp-stack">
          <h3>Bound release</h3>
          <Facts rows={[
            ['Release', bound ? <code>{bound}</code> : 'Unknown'],
            ['Image', imageLabel ? <code>{imageLabel}</code> : 'Unknown'],
            ['Commit', commit ? (
              <Link href={repository && source.commit ? `${repository}/commit/${source.commit}` : undefined}>
                <code>{commit.slice(0, 12)}</code>
              </Link>
            ) : 'Unknown'],
          ]} />
          {(commit || image !== imageLabel) && (
            <details>
              <summary>Full identifiers</summary>
              {image && <p>Image <code>{image}</code></p>}
              {commit && <p>Commit <code>{commit}</code></p>}
            </details>
          )}
          {release && !release.data && <p>Release details · {limitation(release)}</p>}
          <div className="osp-row">
            {canary && <a href={canary}>Rollout details</a>}
            {diagnostics && <a href={diagnostics}>Diagnostics</a>}
          </div>
        </section>}
        <section className="osp-card osp-stack">
          <h3>Source and build</h3>
          <Facts rows={[
            ['Owner', owner ? <Link href={host.href('owner', context)}>{owner}</Link> : 'Unverified'],
            ['Repository', repository ? <a href={repository}>{source.slug}</a> : 'Unverified'],
            ...sourceRows,
            ['Build', run ? <a href={run.href}>{run.outcome} · Run {run.id}</a> : 'Unknown'],
          ]} />
          {source.reason && (!source.slug || bound) && <p className="osp-muted">{source.reason}</p>}
          {runs && !run && (
            <p className="osp-muted">{runs.state === 'ready' || runs.state === 'empty'
              ? 'No recent build matches this repository and commit.' : `Build results · ${limitation(runs)}`}</p>
          )}
          {repository && <a href={`${repository}/actions`}>GitHub Actions</a>}
        </section>
      </div>
      <Sources rows={[
        ['Component', component], ['Catalogue', registered], ['Release binding', binding],
        ['Component release', release], ['Rollout', rollout], ['GitHub Actions', runs],
      ]} />
    </>
  )
}
