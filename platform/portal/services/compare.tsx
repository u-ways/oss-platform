import { useState } from 'react'
import type { PortalContext, PortalHost } from '../contract'
import { deployment } from './deployment'
import type { Deployment } from './deployment'
import { definitionChanges } from './endpoints'
import { githubSlug, imageConflict } from './github'
import { Actions, DeploymentStatus, Facts, Link, Sources, Time, limitation } from './presentation'
import { changedSettings } from './settings'
import { fields, inScope, name, reader, timestamp } from './source'

const environments = ['development', 'staging', 'production']

// A Git target is intent, even when its release happens to match the binding.
// Never choose between contradictory records by response order.
function productionTarget(value: unknown, context: PortalContext) {
  if (!Array.isArray(value)) return
  const records = []
  for (const item of value) {
    const row = fields(item)
    if (row.kind !== 'target' || row.environment !== 'production' || !inScope(row, context)) continue
    const at = timestamp(row.at)
    const release = name(row.release)
    if (!at || !release) return
    records.push({ at, release })
  }
  const latest = records.sort((a, b) => b.at.localeCompare(a.at))[0]
  if (!latest) return null
  if (records.some(row => row.at === latest.at && row.release !== latest.release)) return
  return latest
}

export async function comparison(host: PortalHost, context: PortalContext, signal: AbortSignal) {
  const snapshots = await Promise.all(environments.map(environment => {
    const scope = { ...context, environment }
    return deployment(reader(host, scope, signal), scope)
  }))
  const production = snapshots.find(item => item.context.environment === 'production')!
  const recorded = production.binding.state === 'denied' ? undefined
    : await reader(host, production.context, signal)('history', value => productionTarget(value, production.context))
  return { snapshots, production, recorded }
}

function comparable(item: Deployment) {
  return item.binding.state === 'ready' && item.binding.data?.reconciled && item.release?.state === 'ready'
}

function differences(before: Deployment, after: Deployment) {
  const left = before.release?.data
  const right = after.release?.data
  const from = before.binding.data
  const to = after.binding.data
  if (!left || !right || !from || !to || !comparable(before) || !comparable(after)) return []
  const leftRepo = githubSlug(left.repository)?.toLowerCase()
  const rightRepo = githubSlug(right.repository)?.toLowerCase()
  const conflict = imageConflict(left) || imageConflict(right)
  const knownCommit = !conflict && left.commit && right.commit && leftRepo && rightRepo
  const sameCommit = knownCommit && left.commit === right.commit && leftRepo === rightRepo
  const sameImage = left.image && right.image && left.image === right.image
  const summary: string[] = []
  if (sameImage && sameCommit) summary.push('Same build · image and commit unchanged')
  else {
    if (!left.image || !right.image) summary.push('Image comparison unavailable')
    else summary.push(sameImage ? 'Image unchanged' : 'Image changed')
    if (conflict) summary.push('The recorded commit conflicts with an image tag')
    else if (!knownCommit) summary.push('Source comparison unavailable')
    else if (leftRepo !== rightRepo) summary.push('Source repository changed')
    else summary.push(sameCommit ? 'Commit unchanged' : 'Commit changed')
  }
  summary.push(...definitionChanges(left.endpoints, right.endpoints))
  const settings = changedSettings(from, before.context.environment, to, after.context.environment)
  if (!settings) summary.push('Override comparison unavailable')
  else summary.push(settings.length ? `Changed overrides · ${settings.join(', ')}` : 'Overrides unchanged')
  return summary
}

function Environment({ item, baseline, host, selected }: {
  item: Deployment, baseline?: Deployment, host: PortalHost, selected: boolean
}) {
  const { binding, context, release, health, rollout } = item
  const { environment } = context
  const snapshot = release?.data
  const changes = baseline && baseline !== item ? differences(baseline, item) : []
  const definitions = snapshot?.endpoints?.filter(endpoint => endpoint.schema)
  const canary = environment === 'production' && binding.data && host.href('canary', context)
  const stale = binding.state === 'stale' || release?.state === 'stale' || rollout?.state === 'stale'
  return (
    <section className="osp-card osp-stack">
      <div className="osp-row">
        <h3>
          <Link href={binding.data ? host.href('service', context) : undefined}>
            {environment.charAt(0).toUpperCase() + environment.slice(1)}
          </Link>
        </h3>
        <DeploymentStatus item={item} />
        {selected && <span className="osp-muted">Selected</span>}
      </div>
      {stale && <p>Last known data. Refresh to compare current releases.</p>}
      {binding.data && !binding.data.reconciled && <p>The binding has no current confirmation.</p>}
      {!binding.data ? <p>{binding.state === 'empty' ? 'No release binding.' : limitation(binding)}</p> : (
        <>
          <p>Release <code>{binding.data.release ?? 'unknown'}</code></p>
          {environment === 'production' && health === 'Unknown' && <p>Rollout health unavailable.</p>}
          {canary && <a href={canary}>Rollout details</a>}
          {snapshot ? (
            <>
              {changes.length > 0 && (
                <div>
                  <strong>Compared with {baseline?.context.environment}</strong>
                  <ul>{changes.map(change => <li key={change}>{change}</li>)}</ul>
                </div>
              )}
              <details>
                <summary>Release details</summary>
                <Facts rows={[
                  ['Binding', <code>{binding.data.name}</code>],
                  ['Image', <code>{snapshot.image ?? 'Unknown'}</code>],
                  ['Repository', githubSlug(snapshot.repository) ?? 'Unknown'],
                  ['Commit', <code>{snapshot.commit ?? 'Unknown'}</code>],
                  ['API definitions', !definitions ? 'Unknown' : definitions.length
                    ? definitions.map(endpoint => `${endpoint.name} · ${endpoint.schema?.kind}`).join(', ') : 'None'],
                ]} />
              </details>
            </>
          ) : <p>Release details · {limitation(release)}</p>}
        </>
      )}
      <Sources rows={[['Binding', binding], ['Release', release], ['Rollout', rollout]]} />
    </section>
  )
}

export function Compare({ host, context, data }: {
  host: PortalHost, context: PortalContext, data: Awaited<ReturnType<typeof comparison>>
}) {
  const { snapshots, production, recorded } = data
  const available = snapshots.filter(comparable)
  const [reference, setReference] = useState('production')
  const baseline = available.find(item => item.context.environment === reference)
    ?? available.find(item => item.context.environment === context.environment) ?? available[0]
  const git = recorded?.data
  const current = production.binding.state === 'ready' && production.binding.data?.reconciled &&
    production.binding.data.release
  return (
    <>
      <div className="osp-row">
        <h2>Compare releases</h2>
        {available.length > 1 && (
          <label>Compare against{' '}
            <select value={baseline?.context.environment} onChange={event => setReference(event.target.value)}>
              {available.map(({ context: scope }) =>
                <option key={scope.environment} value={scope.environment}>{scope.environment}</option>)}
            </select>
          </label>
        )}
      </div>
      {available.length < 2 && <p>Two current bound releases are needed to show differences.</p>}
      <div className="osp-grid">
        {snapshots.map(item => (
          <Environment key={item.context.environment} host={host} item={item} baseline={baseline}
            selected={item.context.environment === context.environment} />
        ))}
      </div>
      <section className="osp-card">
        <h3>Production target in Git</h3>
        {git ? (
          <p>
            {recorded.state === 'stale' && 'Last known target · '}
            <code>{git.release}</code> recorded <Time at={git.at} />.{' '}
            {current && recorded.state === 'ready' &&
              (current === git.release ? 'Matches the binding. ' : 'Differs from the binding. ')}
            A Git record alone cannot confirm deployment.
          </p>
        ) : <p>{recorded?.state === 'ready' || recorded?.state === 'empty'
          ? 'Git target unavailable. Check the release record before promotion.' : limitation(recorded)}</p>}
      </section>
      <Actions host={host} context={context} links={[['api', 'View API'], ['history', 'View history']]} />
    </>
  )
}
