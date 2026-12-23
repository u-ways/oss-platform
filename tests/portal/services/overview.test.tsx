import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import type { PortalHost, PortalResult } from '../../../platform/portal/contract'
import { loadService, ServiceContent, ServiceView } from '../../../platform/portal/services'
import { githubSlug } from '../../../platform/portal/services/github'
import { fixtureHost } from '../fixture'
import { commit, context, fixtures, links, observedAt, otherTeam, ready, serviceRows } from './data'
import type { Replies } from './data'

async function render(override: Replies = {}, href: PortalHost['href'] = links) {
  const host = fixtureHost(serviceRows(context, override), href)
  const page = await loadService({ host, context, view: 'service' }, new AbortController().signal)
  return renderToStaticMarkup(<ServiceContent host={host} page={page} />)
}

test('missing catalogue slug uses the component, with full-scope links and only the matching build', async () => {
  const html = await render()
  for (const view of ['owner', 'api', 'compare', 'history', 'diagnostics'] as const) {
    assert.ok(html.includes(`href="${links(view, context)}"`))
  }
  assert.match(html, /group:default\/team-amber/)
  assert.match(html, /href="https:\/\/github\.com\/example\/ledger"/)
  assert.match(html, /href="https:\/\/github\.com\/example\/ledger\/actions"/)
  assert.ok(html.includes(`href="https://github.com/example/ledger/commit/${commit}"`))
  assert.match(html, /actions\/runs\/10">Failed/)
  assert.doesNotMatch(html, /runs\/1[12]|Passed/)
  assert.ok(html.includes(`ghcr.io/example/ledger:${commit}`))
  assert.match(html, /ledger-development-v1/)
  assert.match(html, /Ready/)
  assert.match(html, /2026-02-02 12:02:00 UTC/)
})

test('omits absent destinations, still shows the owner and a repository without a build', async () => {
  const html = await render({ release: { state: 'unavailable' } }, () => undefined)
  assert.match(html, /group:default\/team-amber/)
  assert.match(html, /GitHub Actions/)
  assert.match(html, /Unknown/)
  assert.doesNotMatch(html, /actions\/runs|href="\/|href="undefined"/)
})

test('an unbound service offers a comparison without a list of unknown release fields', async () => {
  const html = await render({ binding: { state: 'empty' } })
  assert.match(html, /Unbound/)
  assert.match(html, /no release binding/)
  assert.doesNotMatch(html, /Bound release|Full identifiers|ghcr\.io|runs\//)
  assert.ok(html.indexOf('Compare releases') < html.indexOf('View API'))
})

test('rejects catalogue evidence from a different provider namespace or project', async () => {
  const wrongProject = fixtures().catalogue
  wrongProject.component.metadata.annotations['openchoreo.io/project'] = otherTeam.project
  for (const catalogue of [fixtures(otherTeam).catalogue, wrongProject]) {
    const html = await render({ catalogue: ready(catalogue) })
    assert.match(html, /Catalogue · Unverified record/)
    assert.doesNotMatch(html, /team-blue/)
    assert.match(html, /group:default\/team-amber/)
  }
})

test('requires the complete commit and matching release, never a branch head or an image tag alone', async () => {
  const { release, builds } = fixtures()
  release.spec.workload.source.commit = commit.slice(0, 12)
  const short = await render({ release: ready(release) })
  assert.doesNotMatch(short, /actions\/runs|\/commit\//)
  const mismatch = await render({ release: ready(fixtures(otherTeam).release) })
  assert.doesNotMatch(mismatch, /actions\/runs|ghcr\.io/)
  assert.match(mismatch, /Unverified record/)
  const wrongName = fixtures().release
  wrongName.metadata.name = 'different-release'
  assert.doesNotMatch(await render({ release: ready(wrongName) }), /ghcr\.io/)
  assert.doesNotMatch(await render({ builds: ready(builds.slice(0, 2)) }), /actions\/runs|Passed/)
  const foreign = { ...builds[2], ...otherTeam }
  assert.doesNotMatch(await render({ builds: ready([foreign]) }), /actions\/runs|Failed/)
  assert.doesNotMatch(await render({ builds: { state: 'stale', data: builds, observedAt } }), /actions\/runs/)
})

test('does not turn invalid or conflicting evidence into links', async () => {
  for (const value of [
    'https://github.com.evil.test/example/ledger', 'https://example.test/x/y', 'org/..', 'org/.',
    'org/repo/extra', 'org//repo', 'org/rep%2fo', 'org/repo#hi', 'https://token@github.com/a/b',
    '  org/repo', 'javascript:alert(1)', 'org/repo\n', 'org/repo?redirect=a',
  ]) assert.equal(githubSlug(value), undefined)
  const { component, release } = fixtures()
  component.metadata.annotations['github.com/project-slug'] = 'other/repository'
  assert.doesNotMatch(await render({ component: ready(component) }), /https:\/\/github\.com|Passed|Failed/)
  release.spec.workload.source.repository = 'https://untrusted.test/example/ledger'
  const invalid = await render({ release: ready(release) })
  assert.match(invalid, /invalid/)
  assert.doesNotMatch(invalid, /https:\/\/github\.com|untrusted\.test/)
  const badTag = fixtures().release
  badTag.spec.workload.container.image = `ghcr.io/example/ledger:${'c'.repeat(40)}`
  assert.match(await render({ release: ready(badTag) }), /image tag and recorded commit disagree/)
  const missing = await render({
    component: ready({ ...component, metadata: { ...component.metadata, annotations: {} } }),
    release: { state: 'empty' },
  })
  assert.match(missing, /No GitHub repository/)
  assert.doesNotMatch(missing, /github\.com/)
})

test('denied or mismatched component prevents subsequent reads and suppresses every service link', async () => {
  for (const result of [
    { state: 'denied' } as const,
    { state: 'denied', data: fixtures().component } as const,
    ready(fixtures(otherTeam).component),
  ]) {
    const calls: string[] = []
    const host: PortalHost = {
      async read(source) { calls.push(source); return result },
      href() { throw new Error('No links should be built') },
    }
    const page = await loadService({ host, context, view: 'service' }, new AbortController().signal)
    assert.deepEqual(calls, ['component'])
    const html = renderToStaticMarkup(<ServiceContent page={page} host={host} />)
    assert.match(html, /Access denied|Unverified record/)
    assert.doesNotMatch(html, /href=|team-amber|team-blue/)
  }
})

test('a current suspended primary workload is visible outside production', async () => {
  const { binding } = fixtures()
  const suspended = { type: 'ResourcesReady', status: 'True', reason: 'ReadyWithSuspendedResources' }
  const withReason = (observedGeneration: number) => ready({
    ...binding, status: { conditions: [...binding.status.conditions, { ...suspended, observedGeneration }] },
  })
  assert.match(await render({ binding: withReason(3) }), /Suspended/)
  assert.doesNotMatch(await render({ binding: withReason(2) }), /Suspended/)
})

test('a caller switch cancels the old request even if the host resolves after cancellation', async () => {
  const controller = new AbortController()
  let resolve!: (result: PortalResult) => void
  const pending = new Promise<PortalResult>(done => { resolve = done })
  const host: PortalHost = { read: () => pending, href: links }
  const old = loadService({ host, context, view: 'service' }, controller.signal)
  controller.abort()
  const denied = await render({ component: { state: 'denied' } })
  resolve(ready(fixtures().component))
  assert.equal((await old).view, 'limited')
  assert.match(denied, /Access denied/)
  assert.doesNotMatch(denied, /href=/)
  const initial = renderToStaticMarkup(<ServiceView host={host} context={otherTeam} view="service" />)
  assert.match(initial, /Loading service/)
  assert.doesNotMatch(initial, /href=|team-amber/)
})

test('partial reads never expose transport errors, stale readiness or unrelated controller messages', async () => {
  const { binding } = fixtures()
  binding.status.conditions[0]!.observedGeneration = 2
  const previous = await render({ binding: ready(binding) })
  assert.match(previous, /no current confirmation/)
  assert.doesNotMatch(previous, />Ready<|actions\/runs/)
  const base = fixtureHost(serviceRows(), links)
  const host: PortalHost = {
    ...base,
    read(source, scope, signal) {
      if (source === 'builds') throw new Error('UNSAFE_RESPONSE')
      return base.read(source, scope, signal)
    },
  }
  const page = await loadService({ host, context, view: 'service' }, new AbortController().signal)
  const html = renderToStaticMarkup(<ServiceContent host={host} page={page} />)
  assert.match(html, /Build results · Unavailable/)
  assert.doesNotMatch(html, /UNSAFE_RESPONSE/)
})
