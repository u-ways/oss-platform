import type { PortalContext } from '../contract'
import { fullCommit } from './deployment'
import { buildOutcome, githubSlug, runId } from './github'
import { actor, fields, inScope, name, timestamp } from './source'

export type EventKind = 'commit' | 'build' | 'snapshot' | 'binding' | 'readiness' | 'promotion' | 'rollback' | 'target'

export type ServiceEvent = {
  kind: EventKind
  at: string
  actor?: string
  environment?: string
  release?: string
  commit?: string
  runId?: string
  outcome: string
  automatic?: boolean
}

function outcome(value: unknown) {
  switch (value) {
    case 'success': return 'Succeeded'
    case 'failure': return 'Failed'
    case 'pending': return 'Pending'
    case 'cancelled': return 'Cancelled'
    case 'recovered': return 'Recovered'
    default: return 'Unknown'
  }
}

function event(value: unknown, context: PortalContext, slug?: string): ServiceEvent | undefined {
  const row = fields(value)
  const { kind, environment } = row
  const at = timestamp(row.at)
  if (!at || !inScope(row, context)) return

  const common = { at, actor: actor(row.actor) }
  const repository = githubSlug(row.repository)
  const commit = slug && repository?.toLowerCase() === slug.toLowerCase() ? fullCommit(row.commit) : undefined
  const release = name(row.release)
  if (kind === 'commit' || kind === 'build') {
    if (!commit) return
    return {
      ...common, kind, commit, release, environment: environment === context.environment ? environment : undefined,
      runId: kind === 'build' ? runId(row.runId) : undefined,
      outcome: kind === 'build' ? buildOutcome(row.outcome) : 'Authored',
    }
  }
  if (kind === 'snapshot' && release && environment === undefined) {
    return { ...common, kind, release, outcome: 'Created' }
  }
  if (environment !== context.environment) return
  if (kind === 'readiness' && release && (row.outcome === 'ready' || row.outcome === 'not_ready')) {
    return { ...common, kind, release, environment, outcome: row.outcome === 'ready' ? 'Ready' : 'Not ready' }
  }
  if (kind === 'target') {
    if (environment !== 'production' || !release) return
    return { ...common, kind, environment, release, outcome: 'Recorded target' }
  }
  if (kind !== 'binding' && kind !== 'promotion' && kind !== 'rollback') return
  if (row.commit !== undefined && !commit) return
  if (row.repository !== undefined && (!slug || repository?.toLowerCase() !== slug.toLowerCase())) return
  return {
    ...common, kind, environment, release, commit,
    outcome: kind === 'binding' ? 'Binding changed' : outcome(row.outcome),
    automatic: kind === 'rollback' && typeof row.automatic === 'boolean' ? row.automatic : undefined,
  }
}

export function events(data: unknown, context: PortalContext, slug?: string) {
  if (!Array.isArray(data)) return
  const records = data.map(value => event(value, context, slug)).filter(item => item !== undefined)
  return { records, incomplete: records.length !== data.length }
}

type Evidence = {
  release?: string
  commit?: string
  authoredAt?: string
  boundAt?: string
  environment: string
}

// A release name alone does not establish a deployment. Enrich a recorded
// action only if the authorised evidence ties that release to a single commit.
export function timeline(
  records: ServiceEvent[],
  evidence: Evidence,
  runs: { id: string, commit: string, at?: string, outcome: string, actor?: string }[],
) {
  const { commit, release, environment, authoredAt, boundAt } = evidence
  const entries = [...records]
  if (commit && authoredAt && !entries.some(item => item.kind === 'commit' && item.commit === commit)) {
    entries.push({ kind: 'commit', at: authoredAt, commit, outcome: 'Authored' })
  }
  if (release && boundAt && !entries.some(item => item.kind === 'binding' && item.release === release && item.at === boundAt)) {
    entries.push({ kind: 'binding', at: boundAt, release, environment, outcome: 'Binding changed' })
  }
  for (const run of runs) {
    // Reruns can share a GitHub run ID and commit. A later attempt has its own
    // time, result and actor, even when it retried the same revision.
    if (!run.at) continue
    const index = entries.findIndex(item => item.kind === 'build' && item.runId === run.id &&
      item.commit === run.commit && item.at === run.at)
    const existing = entries[index]
    if (existing) {
      entries[index] = {
        ...existing, actor: existing.actor ?? run.actor,
        outcome: existing.outcome === 'Unknown' ? run.outcome : existing.outcome,
      }
      continue
    }
    entries.push({
      kind: 'build', at: run.at, commit: run.commit, runId: run.id,
      actor: run.actor, outcome: run.outcome,
    })
  }

  const identities = new Map<string, Set<string>>()
  function remember(key?: string, sha?: string) {
    if (!key || !sha) return
    const commits = identities.get(key) ?? new Set<string>()
    commits.add(sha)
    identities.set(key, commits)
  }
  remember(release, commit)
  for (const row of entries) remember(row.release, row.commit)
  return entries.map(row => {
    if (row.kind === 'target' || row.commit || !row.release) return row
    const commits = identities.get(row.release)
    if (commits?.size !== 1) return row
    return { ...row, commit: [...commits][0] }
  }).sort((a, b) => b.at.localeCompare(a.at))
}
