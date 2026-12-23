import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import { loadService, ServiceContent } from '../../../platform/portal/services'
import { events, timeline } from '../../../platform/portal/services/events'
import { fixtureHost } from '../fixture'
import { commit, context, fixtures, links, otherTeam, ready, repository, serviceRows } from './data'
import type { Replies } from './data'

const production = { ...context, environment: 'production' }
const release = fixtures(production).release.metadata.name
const authored = { kind: 'commit', at: '2026-02-01T10:00:00Z', repository, commit, actor: 'author' }
const build = { kind: 'build', at: '2026-02-01T10:20:00Z', repository, commit, outcome: 'success', runId: 26 }
const promotion = {
  kind: 'promotion', at: '2026-02-01T11:00:00Z', release, environment: 'production',
  actor: 'reviewer', outcome: 'success',
}
const rollback = {
  kind: 'rollback', at: '2026-02-01T12:15:00+01:00', release, environment: 'production',
  actor: 'rollout-controller', automatic: true, outcome: 'recovered',
}
const target = { kind: 'target', at: '2026-02-01T09:00:00Z', environment: 'production', release: 'future-target' }

async function render(overrides: Replies) {
  const host = fixtureHost(serviceRows(production, { builds: { state: 'unavailable' }, ...overrides }), links)
  const page = await loadService({ host, context: production, view: 'history' }, new AbortController().signal)
  assert.equal(page.view, 'history')
  return { html: renderToStaticMarkup(<ServiceContent host={host} page={page} />), entries: page.data.entries }
}

test('links four dated actions by recorded repository, commit and release, newest first', async () => {
  const { entries, html } = await render({
    history: ready([promotion, authored, rollback, build]),
    builds: ready([{ ...build, id: build.runId }]),
  })
  assert.deepEqual(entries.map(item => item.kind), ['rollback', 'promotion', 'build', 'commit'])
  assert.deepEqual(entries.map(item => item.actor), ['rollout-controller', 'reviewer', undefined, 'author'])
  assert.ok(entries.every(item => item.commit === commit))
  assert.match(html, /Automatic rollback/)
  assert.match(html, /Recovered/)
  assert.match(html, /2026-02-01 11:15:00 UTC/)
  assert.match(html, /Actor · reviewer/)
  assert.match(html, /actions\/runs\/26/)
  assert.match(html, /Passed/)
  assert.ok(html.includes(`href="https://github.com/${repository}/commit/${commit}"`))
  assert.ok(html.includes(`href="${links('events', production)}"`))
  assert.doesNotMatch(html, /Manual rollback|History is incomplete/)
})

test('an unaudited binding and a Git target never imply promotion, deployment or an actor', async () => {
  const { entries, html } = await render({
    history: ready([target, { ...promotion, kind: 'binding', actor: undefined, owner: 'SHOULD_NOT_APPEAR' }, authored]),
  })
  assert.deepEqual(entries.map(item => item.kind), ['binding', 'commit', 'target'])
  assert.equal(entries[0]?.actor, undefined)
  assert.equal(entries[2]?.commit, undefined)
  assert.match(html, /History is incomplete/)
  assert.match(html, /Actor · Unknown/)
  assert.match(html, /Recorded target/)
  assert.match(html, /future-target/)
  assert.doesNotMatch(html, /SHOULD_NOT_APPEAR|Promotion|went live|deployed/)
})

test('uses only recorded dates from the binding and snapshot when other sources are unavailable', async () => {
  const { binding } = fixtures(production)
  const bound = { ...binding, status: { ...binding.status, lastSpecUpdateTime: promotion.at } }
  const { entries, html } = await render({ binding: ready(bound), history: { state: 'denied' } })
  assert.deepEqual(entries.map(item => item.kind), ['binding', 'commit'])
  assert.ok(entries.every(item => item.actor === undefined))
  assert.match(html, /Deployment history · Access denied/)
  assert.match(html, /Build history · Unavailable/)
  assert.doesNotMatch(html, /Promotion|rollback/)
  const empty = await render({ binding: { state: 'empty' }, history: { state: 'empty' } })
  assert.match(empty.html, /No dated events/)
  assert.equal(empty.entries.length, 0)
})

test('accepts explicit manual recovery and excludes malformed, cross-team and unverified source events', async () => {
  const { html, entries } = await render({ history: ready([
    { ...rollback, automatic: false }, { ...promotion, namespace: otherTeam.namespace },
    { ...promotion, at: '2026-02-31T11:00:00Z' }, { ...promotion, at: '2026-02-01' },
    { ...promotion, environment: 'development' }, { ...promotion, project: 'another-project' },
    { ...authored, repository: 'wrong/repo' }, { ...build, commit: commit.slice(0, 12) },
    { ...build, repository: 'https://invalid.test/forge/project' }, { ...target, component: 'other' },
    { ...promotion, kind: 'not-an-event', message: 'HIDDEN_MESSAGE' },
  ]) })
  assert.deepEqual(entries.map(item => item.kind), ['rollback', 'commit'])
  assert.match(html, /Manual rollback/)
  assert.match(html, /Some events could not be verified/)
  assert.doesNotMatch(html, /wrong\/repo|invalid\.test|HIDDEN_MESSAGE|Automatic rollback|reviewer/)
})

test('conflicting release evidence cannot supply a commit to an uncorrelated action', () => {
  const records = events([
    { ...promotion, repository, commit: 'be'.repeat(20) }, rollback, target,
  ], production, repository)!.records
  const result = timeline(records, { environment: production.environment, release, commit }, [])
  assert.equal(result[0]?.kind, 'rollback')
  assert.equal(result[0]?.commit, undefined)
  assert.equal(result[2]?.kind, 'target')
  assert.equal(result[2]?.commit, undefined)
})

test('a previous release joins on its own recorded build even when a newer snapshot is bound', () => {
  const previous = 'ledger-production-previous'
  const historical = 'de'.repeat(20)
  const records = events([
    { ...build, release: previous, commit: historical, environment: 'production' },
    { ...promotion, repository, release: previous }, { ...rollback, release: previous },
  ], production, repository)!.records
  const result = timeline(records, { environment: production.environment, release, commit }, [])
  assert.equal(result.length, 3)
  assert.ok(result.every(item => item.commit === historical && item.release === previous))
  assert.ok(result.every(item => item.environment === 'production'))
})

test('fills missing build details from the exact run only', async () => {
  const { entries } = await render({
    history: ready([{ ...build, outcome: undefined }]),
    builds: ready([
      { ...build, ...otherTeam, id: build.runId, actor: 'foreign' },
      { ...build, id: build.runId, actor: 'builder' },
    ]),
  })
  const runs = entries.filter(item => item.kind === 'build')
  assert.equal(runs.length, 1)
  assert.equal(runs[0]?.actor, 'builder')
  assert.equal(runs[0]?.outcome, 'Passed')
})

test('a later CI attempt cannot supply the original build actor or outcome', async () => {
  const rerunAt = '2026-02-01T14:20:00Z'
  const { entries, html } = await render({
    history: ready([{ ...build, outcome: undefined }]),
    builds: ready([
      { ...build, id: build.runId, at: rerunAt, actor: 'retry-owner' },
      { ...build, id: build.runId, at: undefined, actor: 'undated' },
    ]),
  })
  const runs = entries.filter(item => item.kind === 'build')
  assert.deepEqual(runs.map(item => [item.at, item.actor, item.outcome]), [
    [new Date(rerunAt).toISOString(), 'retry-owner', 'Passed'],
    [new Date(build.at).toISOString(), undefined, 'Unknown'],
  ])
  assert.doesNotMatch(html, /undated/)
  assert.match(html, /Builds without a timestamp are omitted/)
})

test('a verified authored commit survives a missing image without claiming a deployed build', async () => {
  const { release } = fixtures(production)
  const workload = { ...release.spec.workload, container: {} }
  const override = { release: ready({ ...release, spec: { ...release.spec, workload } }) }
  const { entries, html } = await render(override)
  assert.deepEqual(entries.map(entry => entry.kind), ['commit'])
  const commitLink = `https://github.com/${repository}/commit/${commit}`
  assert.ok(html.includes(commitLink))
  const host = fixtureHost(serviceRows(production, override), links)
  const page = await loadService({ host, context: production, view: 'service' }, new AbortController().signal)
  const overview = renderToStaticMarkup(<ServiceContent host={host} page={page} />)
  assert.ok(overview.includes(commitLink))
  assert.match(overview, /No image is recorded/)
  assert.doesNotMatch(overview, /actions\/runs/)
})
