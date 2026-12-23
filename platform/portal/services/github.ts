import { fullCommit } from './deployment'
import type { Release } from './deployment'
import type { PortalContext } from '../contract'
import { actor, fields, inScope, timestamp } from './source'
import type { Component } from './source'

// Use only an owner/repo slug or an exact GitHub HTTPS repository URL.
// Rebuild links from the identity, never from a run's URL or an arbitrary annotation.
export function githubSlug(value: unknown, allowUrl = true) {
  if (typeof value !== 'string' || value.length > 170) return
  const slug = allowUrl && /^https:\/\/github\.com\//i.test(value)
    ? value.slice('https://github.com/'.length).replace(/\/$/, '').replace(/\.git$/i, '')
    : value
  const parts = slug.split('/')
  const [owner, repo] = parts
  if (parts.length !== 2 || !owner || !repo || owner.length > 39 ||
      !/^[a-z0-9]+(?:-[a-z0-9]+)*$/i.test(owner) || !/^[a-z0-9._-]{1,100}$/i.test(repo) ||
      repo === '.' || repo === '..' || /\.git$/i.test(repo)) return
  return slug
}

export type Source = { slug?: string, commit?: string, reason?: string }

export function imageConflict(release: Release) {
  const tag = release.image?.split('@')[0]?.match(/:([0-9a-f]{40})$/i)?.[1]
  return !!tag && !!release.commit && tag.toLowerCase() !== release.commit
}

export function sourceIdentity(component: Component, catalogue?: Component, release?: Release): Source {
  const evidence = [catalogue?.repository, component.repository, release?.repository]
  const slugs = evidence.map((value, index) => githubSlug(value, index === 2))
  const slug = slugs.find(Boolean)
  if (evidence.some((value, index) => value !== undefined && !slugs[index])) {
    return { reason: 'A source reference is invalid. Check the GitHub repository on the component and release.' }
  }
  if (!slug) return { reason: 'No GitHub repository is recorded.' }
  if (slugs.some(value => value && value.toLowerCase() !== slug.toLowerCase())) {
    return { reason: 'The recorded repositories disagree. Check the component, catalogue and bound release.' }
  }
  if (!release?.repository || !release.commit) {
    return { slug, reason: 'The release needs a repository, full commit and image to identify a build.' }
  }
  if (imageConflict(release)) {
    return { reason: 'The image tag and recorded commit disagree. Check the release source.' }
  }
  if (!release.image) {
    return { slug, commit: release.commit, reason: 'No image is recorded for this build.' }
  }
  return { slug, commit: release.commit }
}

export function runId(value: unknown) {
  if (typeof value === 'number' && Number.isSafeInteger(value) && value > 0) return String(value)
  if (typeof value === 'string' && /^[1-9][0-9]{0,19}$/.test(value)) return value
  return undefined
}

export function buildOutcome(value: unknown) {
  switch (value) {
    case 'success': return 'Passed'
    case 'failure': return 'Failed'
    case 'cancelled': return 'Cancelled'
    case 'in_progress': return 'In progress'
    case 'queued': return 'Queued'
    case 'timed_out': return 'Timed out'
    case 'skipped': return 'Skipped'
    default: return 'Unknown'
  }
}

export function builds(data: unknown, context: PortalContext, slug: string, commit?: string) {
  if (!Array.isArray(data)) return
  const matched = data.flatMap(row => {
    const run = fields(row)
    const id = runId(run.id)
    const sha = fullCommit(run.commit)
    if (!inScope(run, context) || !id || !sha || (commit && sha !== commit) ||
        githubSlug(run.repository)?.toLowerCase() !== slug.toLowerCase()) return []
    return [{
      id, commit: sha, outcome: buildOutcome(run.outcome), at: timestamp(run.at), actor: actor(run.actor),
      href: `https://github.com/${slug}/actions/runs/${id}`,
    }]
  })
  return matched.sort((a, b) => (b.at ?? '').localeCompare(a.at ?? ''))
}
