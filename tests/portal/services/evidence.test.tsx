import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import { type Read, ReadError } from '../../../platform/portal/access'
import { readBuilds } from '../../../platform/portal/evidence'
import { createHost } from '../../../platform/portal/host'
import { register } from '../../../platform/portal/registry'
import { loadService, ServiceContent } from '../../../platform/portal/services'
import { directory, flatBinding, partner, scope } from '../example'
import { commit, fixtures } from './data'

const slug = 'u-ways/osp-smoke-api'
const { component, release } = fixtures(scope, slug)
const binding = {
  ...flatBinding(), releaseName: release.metadata.name, lastSpecUpdateTime: '2026-02-01T13:00:00Z',
  conditions: [{ type: 'Ready', status: 'True', lastTransitionTime: '2026-02-01T13:01:00Z' }],
}
const snapshot = {
  ...release, metadata: { ...release.metadata, creationTimestamp: '2026-02-01T12:00:00Z' },
}
const repository = { full_name: slug, private: false }
const run = {
  repository, head_repository: repository, head_sha: commit, event: 'push', head_branch: 'main',
  path: '.github/workflows/CI.yml', id: 77, run_started_at: '2026-02-01T11:00:00Z',
  status: 'completed', conclusion: 'success', triggering_actor: { login: 'actor' },
  display_title: 'PRIVATE_MARKER', html_url: 'https://untrusted.test',
}

function service(read: Read, permission: 'allowed' | 'denied' = 'allowed') {
  return createHost(read, directory(scope), register(() => null), scope, new Map([[scope.environment, permission]]))
}

const native: Read = async (path, selection) => {
  if (path === 'platform-resource/definition') return { success: true, data: component }
  if (path === 'component-release') return { success: true, data: release }
  if (path === 'release-bindings') return { success: true, data: { items: [binding] } }
  if (path === 'component-releases') {
    assert.deepEqual(selection, { namespaceName: scope.namespace, componentName: scope.component })
    return { success: true, data: { items: [snapshot, {
      ...snapshot, metadata: { ...snapshot.metadata, name: 'foreign' }, spec: fixtures(partner).release.spec,
    }] } }
  }
  throw new ReadError('denied')
}

test('only the reviewed public workflow can corroborate a build, without sending the selected commit', async t => {
  const network = t.mock.method(globalThis, 'fetch', async (url: string, options: RequestInit) => {
    assert.equal(url, 'https://api.github.com/repos/u-ways/osp-smoke-api/actions/workflows/CI.yml/runs?event=push&branch=main&per_page=50')
    assert.equal(options.credentials, 'omit')
    assert.equal(options.redirect, 'error')
    assert.equal(options.referrerPolicy, 'no-referrer')
    assert.equal(options.headers, undefined)
    assert.equal(options.body, undefined)
    return Response.json({ workflow_runs: [
      { ...run, head_sha: 'b'.repeat(40) }, { ...run, head_repository: { ...repository, private: true } },
      { ...run, repository: { ...repository, full_name: 'foreign/repository' } },
      { ...run, path: '.github/workflows/Release.yml' }, { ...run, event: 'pull_request' }, run,
    ] })
  })
  const result = await service(native).read('builds', scope, new AbortController().signal)
  assert.ok('data' in result)
  assert.deepEqual(result.data, [{ repository: slug, commit, id: 77, at: run.run_started_at, outcome: 'success', actor: 'actor' }])
  assert.equal(network.mock.callCount(), 1)
})

test('no lookup for private, conflicting, unapproved, denied or cancelled selections', async t => {
  const network = t.mock.method(globalThis, 'fetch', async () => { throw new Error('unexpected request') })
  const { signal } = new AbortController()
  await assert.rejects(readBuilds(partner, component, slug, release, signal))
  await assert.rejects(readBuilds(scope, component, 'other/repo', release, signal))
  await assert.rejects(readBuilds(scope, fixtures(scope).component, slug, release, signal))
  const changed = { ...release.spec.workload, container: { image: 'ghcr.io/other/repo:' + commit } }
  await assert.rejects(readBuilds(scope, component, slug, { spec: { workload: changed } }, signal))
  await assert.rejects(readBuilds(scope, component, slug, release, AbortSignal.abort()))
  for (const source of ['builds', 'history'] as const) {
    assert.deepEqual(await service(native, 'denied').read(source, scope, signal), { state: 'denied' })
  }
  assert.equal(network.mock.callCount(), 0)
})

test('the host preserves scoped snapshot, binding and readiness times without audit access or GitHub', async t => {
  t.mock.method(globalThis, 'fetch', async () => Response.json({}, { status: 403 }))
  const host = service(native)
  const page = await loadService({ host, context: scope, view: 'history' }, new AbortController().signal)
  assert.equal(page.view, 'history')
  assert.deepEqual(page.data.entries.map(item => item.kind), ['readiness', 'binding', 'snapshot', 'commit'])
  const html = renderToStaticMarkup(<ServiceContent host={host} page={page} />)
  assert.match(html, /Component snapshot/)
  assert.match(html, /2026-02-01 13:01:00 UTC/)
  assert.match(html, /Promotion and rollback records are unavailable/)
  assert.match(html, /Actor · Unknown/)
  assert.match(html, /Build history · Unavailable/)
  assert.doesNotMatch(html, /foreign|PRIVATE_MARKER|untrusted/)
})

test('a Ready transition predating the current spec cannot establish readiness for this release', async () => {
  const host = service(async (path, ...params) => path === 'release-bindings'
    ? { success: true, data: { items: [{ ...binding, lastSpecUpdateTime: '2026-02-01T14:00:00Z' }] } }
    : native(path, ...params))
  const history = await host.read('history', scope, new AbortController().signal)
  assert.ok('data' in history)
  assert.doesNotMatch(JSON.stringify(history.data), /readiness|foreign|workload|container/)
})

const production = { ...scope, environment: 'production' }
const deployed = fixtures(production, slug).release
const platform = 'https://api.github.com/repos/u-ways/oss-platform'
const record = 'releases/team-payments/osp-smoke-api/production.yaml'
const sha = 'c'.repeat(40)
const at = '2026-02-01T09:30:00Z'
const revision = { sha, url: `${platform}/commits/${sha}`, commit: { committer: { date: at } } }
const pinned = `${platform}/contents/${record}?ref=${sha}`
const manifest = `apiVersion: openchoreo.dev/v1alpha1
kind: ReleaseBinding
metadata: {namespace: team-payments, name: osp-smoke-api-production}
spec:
  owner: {componentName: osp-smoke-api, projectName: payments}
  environment: production
  releaseName: osp-smoke-api-intended
  workloadOverrides: {container: {env: [{key: EXAMPLE, value: PRIVATE_MARKER}]}}
`
function file(content = manifest) {
  return { type: 'file', encoding: 'base64', path: record, url: pinned, size: content.length, content: btoa(content) }
}

function productionHistory(permission: 'denied' | 'allowed' = 'allowed', project = component) {
  const host = createHost(async (path, ...params) => {
    if (path === 'release-bindings') return { success: true, data: { items: [{
      ...binding, name: 'osp-smoke-api-production', environment: 'production', releaseName: deployed.metadata.name,
    }] } }
    if (path === 'platform-resource/definition') return { success: true, data: project }
    if (path === 'component-release') return { success: true, data: deployed }
    return native(path, ...params)
  }, directory(production), register(() => null), production, new Map([['production', permission]]))
  return host.read('history', production, new AbortController().signal)
}

test('production reads one public revision then the pinned record, projecting only dated Git intent', async t => {
  const urls: string[] = []
  t.mock.method(globalThis, 'fetch', async (url: string, options: RequestInit) => {
    urls.push(url)
    assert.equal(options.credentials, 'omit')
    assert.equal(options.referrerPolicy, 'no-referrer')
    assert.equal(options.redirect, 'error')
    assert.equal(options.headers, undefined)
    assert.equal(options.body, undefined)
    return Response.json(url === pinned ? file() : [revision])
  })
  assert.deepEqual(await productionHistory('denied'), { state: 'denied' })
  await productionHistory('allowed', fixtures(scope, 'another/repo').component)
  await service(native).read('history', scope, new AbortController().signal)
  assert.equal(urls.length, 0)
  const result = await productionHistory()
  assert.deepEqual(urls, [`${platform}/commits?sha=main&path=${record}&per_page=1`, pinned])
  assert.ok('data' in result && Array.isArray(result.data))
  assert.deepEqual(result.data.filter(row => row.kind === 'target'), [{
    kind: 'target', release: 'osp-smoke-api-intended', at, environment: 'production',
  }])
  assert.doesNotMatch(JSON.stringify(result.data), /PRIVATE_MARKER|workloadOverrides|container|authoredAt/)
})

test('missing or contradictory Git evidence cannot replace confirmed OpenChoreo records', async t => {
  let replies: unknown[] = []
  t.mock.method(globalThis, 'fetch', async () => {
    const value = replies.shift()
    return value instanceof Response ? value : Response.json(value)
  })
  for (const cases of [
    [new Response(null, { status: 403 })], [[revision, revision]], [[{ ...revision, sha: '../invalid' }]],
    [[revision], new Response(' '.repeat(65_537))], [[revision], { ...file(), url: pinned + '-other' }],
    [[revision], file(manifest.replace('payments}', 'other}'))],
    [[revision], file(manifest.replace('namespace: team-payments', 'namespace: team-other'))],
    [[revision], file(manifest.replace('environment: production', 'environment: staging'))],
    [[revision], file(manifest.replace('osp-smoke-api-production', 'foreign'))],
    [[revision], file(manifest + '  releaseName: osp-smoke-api-duplicate\n')],
  ]) {
    replies = cases
    const result = await productionHistory()
    assert.ok('data' in result && Array.isArray(result.data))
    assert.deepEqual(result.data.map(row => row.kind), ['snapshot', 'binding', 'readiness'])
    assert.equal(replies.length, 0)
  }
})
