import { test } from 'node:test'
import assert from 'node:assert/strict'
import { connect, ReadError, type Connection, type Read } from '../../platform/portal/access'
import { releaseAccess } from '../../platform/portal/bindings'
import { entry, listing, providedBy } from '../../platform/portal/catalogue'
import { createHost } from '../../platform/portal/host'
import { register } from '../../platform/portal/registry'
import { parseWork, servicePath, workPath } from '../../platform/portal/routes'
import { directory, exampleComponent, exampleEntities, flatBinding, partner, resource, scope } from './example'

const { signal } = new AbortController()
const registry = register(() => null, () => null)
const current = directory(scope, partner)
const responses = (items: unknown[]) => ({ success: true, data: { items } })
const allowed = new Map(['development', 'staging', 'production'].map(name => [name, 'allowed'] as const))
const from = (read: Read) => createHost(read, current, registry, scope, allowed)

test('the transport only calls the discovered local backend and rejects late account responses', async () => {
  let user = 'one'
  let invalidated = false
  let calls = 0
  const connection: Connection = {
    origin: 'https://portal.test',
    async identity() { return user },
    async discover(id) { return `/api/${id}` },
    async fetch(url, options) {
      calls++
      assert.equal(url, 'https://portal.test/api/openchoreo/workload?namespaceName=team-payments')
      assert.equal(options.method, 'GET')
      assert.equal(options.cache, 'no-store')
      assert.equal(options.redirect, 'error')
      assert.ok(options.signal)
      user = 'two'
      return Response.json({ private: 'not for the next session' })
    },
  }
  const read = connect(connection, 'one', () => { invalidated = true })
  await assert.rejects(read('workload', { namespaceName: scope.namespace }, signal), { state: 'denied' })
  assert.ok(invalidated)
  connection.discover = async () => 'https://external.invalid/api'
  await assert.rejects(read('workload', {}, signal), { state: 'unavailable' })
  assert.equal(calls, 1)
})

test('403, missing workload, timeout and a broken page do not become successful listings', async () => {
  let status = 403
  const read = connect({
    origin: 'https://portal.test', identity: async () => 'one', discover: async () => '/api',
    fetch: async () => Response.json({}, { status }),
  }, 'one', () => {})
  assert.deepEqual(await listing(read, 'system', signal), { state: 'denied' })
  status = 404
  assert.deepEqual(await from(read).read('workload', scope, signal), { state: 'empty' })
  assert.deepEqual(await listing(read, 'component', signal), { state: 'unavailable' })
  assert.deepEqual(await listing(async () => { throw new Error('timeout') }, 'api', signal), { state: 'unavailable' })
  assert.deepEqual(await listing(async () => ({ items: [] }), 'api', signal), { state: 'unavailable' })
  assert.deepEqual(await listing(async () => ({ items: [], pageInfo: {} }), 'api', signal), { state: 'empty' })
})

test('cancelled late replies are discarded even when the transport ignores the signal', async () => {
  const controller = new AbortController()
  const pending = from(async () => {
    await Promise.resolve()
    return { success: true, data: exampleComponent() }
  }).read('component', scope, controller.signal)
  controller.abort()
  await assert.rejects(pending, { name: 'AbortError' })
})

test('the directory consumes bounded pages, requests no members or definitions and drops stale orphans', async () => {
  const group = exampleEntities().group
  const result = await listing(async (path, query) => {
    assert.equal(path, 'entities/by-query')
    assert.doesNotMatch(query.fields, /member|relations|definition|profile/i)
    if (query.cursor) return { items: [group, exampleEntities(partner).group], pageInfo: {} }
    return { items: [group], pageInfo: { nextCursor: 'next' } }
  }, 'group', signal)
  assert.ok('data' in result)
  assert.deepEqual(result.data.map(item => item.title), ['Delivery', 'Payments'])
  assert.equal(entry({ ...group, metadata: { ...group.metadata, annotations: { 'backstage.io/orphan': 'true' } } }, 'group'), undefined)
  const loop = await listing(async () => ({ items: [group], pageInfo: { nextCursor: 'same' } }), 'group', signal)
  assert.deepEqual(loop, { state: 'unavailable' })
})

test('provider identity and named routes keep every selection field and omit absent integrations', () => {
  const { api, component } = exampleEntities()
  const service = entry(component, 'component')!
  assert.ok(providedBy(entry(api, 'api')!, service))
  assert.equal(providedBy(entry(api, 'api')!, entry(exampleEntities(partner).component, 'component')!), false)
  const host = createHost(async () => null, current, registry, scope, allowed, { logs: true })
  assert.equal(host.href('owner', scope), '/catalog/default/group/team-payments')
  assert.equal(host.href('definition', scope), '/catalog/team-payments/api/payments-osp-smoke-api-http/definition')
  assert.equal(host.href('logs', scope), '/catalog/team-payments/component/osp-smoke-api/runtime-logs?env=staging&timeRange=10m')
  assert.equal(host.href('logs', { ...scope, environment: 'production' }), undefined)
  assert.equal(host.href('events', scope), undefined)
  assert.equal(host.href('service', partner), undefined)
  const path = host.href('diagnostics', scope)!
  assert.deepEqual(parseWork(path.slice(path.indexOf('?'))), { view: 'diagnostics', context: scope })
  for (const query of ['?namespace=a', path.split('?')[1] + '&extra=yes', path.split('?')[1] + '&view=api',
    workPath('api', { ...scope, component: '../other' }).split('?')[1]]) assert.equal(parseWork(query), undefined)
  assert.equal(createHost(async () => null, current, register(), scope, allowed).href('service', scope), undefined)
  assert.equal(servicePath(register(), service), '/catalog/team-payments/component/osp-smoke-api')
  assert.equal(servicePath(register(), service, 'staging'), '/catalog/team-payments/component/osp-smoke-api/environments/release/staging')
})

test('the host denies unknown scope and identifies unsupported sources before sending a request', async () => {
  let calls = 0
  const host = from(async () => { calls++ })
  for (const other of [partner, { ...scope, project: 'other' }, { ...scope, environment: 'hidden' }]) {
    assert.deepEqual(await host.read('component', other, signal), { state: 'denied' })
  }
  for (const source of ['metrics', 'builds', 'history'] as const) {
    assert.deepEqual(await host.read(source, scope, signal), { state: 'unavailable' })
  }
  assert.equal(calls, 0)
})

test('binding comparison sends only names and validated external routes, never env values or denial messages', async () => {
  const hidden = 'PRIVATE_MARKER'
  const row = (environment: string) => ({
    ...flatBinding({ ...scope, environment }),
    workloadOverrides: { container: { env: [{ key: 'MODE', value: hidden + environment }] } },
    conditions: [{ type: 'Ready', status: 'False', message: hidden }],
    endpoints: [{ name: 'http', externalURLs: Object.fromEntries(
      ['/osp-smoke-api-http', '/osp-smoke-api-http/metrics', '//outside', '/a?token=x', '/wrong-http'].map((path, key) => [key, {
        host: 'staging-team-payments.openchoreoapis.localhost', scheme: 'http', port: 19080, path,
      }])) }],
  })
  const host = from(async () => responses([row('staging'), row('production'), row('other'), flatBinding(partner)]))
  const result = await host.read('binding', scope, signal)
  assert.doesNotMatch(JSON.stringify(result), /PRIVATE_MARKER|delivery|snapshot-other/)
  assert.ok('data' in result)
  assert.deepEqual((result.data as { configurationChanges: unknown }).configurationChanges,
    { production: { releaseName: 'snapshot-production', settings: ['MODE'] } })
  const routes = await host.read('route', scope, signal)
  assert.ok('data' in routes)
  assert.deepEqual(routes.data, [{ endpoint: 'http', prefix: '/osp-smoke-api-http', port: 19080,
    scheme: 'http', host: 'staging-team-payments.openchoreoapis.localhost', releaseName: 'snapshot-staging' }])
})

test('unbound, duplicate, refused and wrong-owner releases cannot produce deployment evidence', async () => {
  const binding = flatBinding()
  for (const [items, state] of [[[], 'empty'], [[binding, binding], 'unavailable']] as const) {
    assert.deepEqual(await from(async () => responses([...items])).read('release', scope, signal), { state })
  }
  const read: Read = async path => {
    if (path === 'release-bindings') return responses([binding])
    if (path === 'component-release') return { success: true, data: {
      metadata: { namespace: scope.namespace, name: binding.releaseName },
      spec: { owner: { componentName: scope.component, projectName: partner.project } },
    } }
    throw new ReadError('denied')
  }
  assert.deepEqual(await from(read).read('release', scope, signal), { state: 'unavailable' })
  assert.deepEqual(await from(read).read('component', scope, signal), { state: 'denied' })
})

test('only nodes of the bound data plane can contribute safe events and Rollout status', async () => {
  const nodes = [
    resource('Deployment', 'orders', { spec: { replicas: 0 } }),
    resource('Rollout', 'orders', {
      spec: { workloadRef: { apiVersion: 'apps/v1', kind: 'Deployment', name: 'orders' } },
      status: { phase: 'Paused', message: 'PRIVATE_MARKER' },
    }),
    resource('Secret', 'PRIVATE_MARKER'),
    resource('Pod', 'orders-a', {
      spec: { containers: [{ env: 'PRIVATE_MARKER' }] },
      status: { containerStatuses: [{ state: { waiting: { reason: 'ImagePullBackOff', message: 'PRIVATE_MARKER' } } }] },
    }),
  ]
  const host = from(async (path, query) => {
    if (path === 'release-bindings') return responses([flatBinding()])
    assert.equal(query.releaseBindingName, 'web-staging')
    if (path === 'resourcetree') return { renderedReleases: [
      { name: 'web-staging', targetPlane: 'dataplane', nodes }, { name: 'PRIVATE_MARKER', targetPlane: 'observabilityplane', nodes },
    ] }
    assert.equal(path, 'resource-events')
    assert.notEqual(query.kind, 'Secret')
    return { events: [{ type: 'Warning', reason: 'Failed', message: 'PRIVATE_MARKER' }] }
  })
  for (const source of ['tree', 'events', 'rollout'] as const) {
    const result = await host.read(source, scope, signal)
    assert.equal(result.state, 'ready')
    assert.doesNotMatch(JSON.stringify(result), /PRIVATE_MARKER/)
    assert.match(JSON.stringify(result), source === 'events' ? /Warning/ : /Paused/)
  }
})

test('per-environment policy decisions gate binding comparisons, links and every dependent source', async () => {
  const decisions: string[] = []
  const calls: string[] = []
  const read = connect({
    origin: 'https://portal.test', identity: async () => 'one', discover: async plugin => `/api/${plugin}`,
    fetch: async (url, options) => {
      const { pathname } = new URL(url)
      if (pathname === '/api/permission/evaluate-with-context') {
        const body = JSON.parse(String(options.body))
        decisions.push(body.environment)
        assert.equal(options.method, 'POST')
        assert.equal(url, 'https://portal.test/api/permission/evaluate-with-context')
        assert.deepEqual(body, { permissionName: 'openchoreo.releasebinding.view',
          resourceRef: 'component:team-payments/osp-smoke-api', environment: body.environment })
        return Response.json(body.environment === 'development' ? {} : { allowed: body.environment === 'staging' })
      }
      calls.push(pathname)
      const row = (environment: string) => ({
        ...flatBinding({ ...scope, environment }),
        workloadOverrides: { container: { env: [{ key: 'SETTING', value: environment }] } },
      })
      return Response.json(responses([row('production'), row('staging'), row('development')]))
    },
  }, 'one', () => {})
  const access = await releaseAccess(read, current, entry(exampleEntities().component, 'component')!, signal)
  assert.deepEqual(decisions.sort(), ['development', 'production', 'staging'])
  const host = createHost(read, current, registry, scope, access)
  const production = { ...scope, environment: 'production' }
  assert.equal(host.href('diagnostics', production), undefined)
  for (const source of ['binding', 'release', 'route', 'tree', 'events', 'rollout', 'analysis'] as const) {
    assert.deepEqual(await host.read(source, production, signal), { state: 'denied' })
  }
  assert.deepEqual(await host.read('binding', { ...scope, environment: 'development' }, signal), { state: 'unavailable' })
  const result = await host.read('binding', scope, signal)
  assert.equal(result.state, 'ready')
  assert.doesNotMatch(JSON.stringify(result), /development|production|SETTING/)
  assert.deepEqual(calls, ['/api/openchoreo/release-bindings'])
})

test('a pending binding cannot hide a healthy sibling or imply a missing definition', async () => {
  const production = { ...scope, environment: 'production' }
  const ready = flatBinding(production)
  const release = (workload: unknown) => from(async path => {
    if (path === 'release-bindings') return responses([{ ...flatBinding(), releaseName: '' }, ready])
    if (path === 'component-release') return { success: true, data: {
      metadata: { name: ready.releaseName, namespace: scope.namespace },
      spec: { owner: { componentName: scope.component, projectName: scope.project }, workload },
    } }
    throw new Error('unexpected request')
  })
  const host = release({ container: { image: 'test/fixture:1' }, endpoints: {
    http: { type: 'HTTP', schema: { type: 'OpenAPI', content: 'openapi: 3.0.0' } },
  } })
  assert.equal((await host.read('tree', scope, signal)).state, 'unavailable')
  const result = await host.read('release', production, signal)
  assert.equal(result.state, 'ready')
  assert.match(JSON.stringify(result), /openapi: 3.0.0/)
  for (const malformed of [undefined, { endpoints: [] }, { endpoints: { http: { schema: { content: 'a'.repeat(512001) } } } }]) {
    assert.deepEqual(await release(malformed).read('release', production, signal), { state: 'unavailable' })
  }
})

test('tree reads share a load and verify the current pin and rendered release identity', async () => {
  const binding = flatBinding()
  let trees = 0
  let lists = 0
  const host = from(async path => {
    if (path === 'release-bindings') {
      lists++
      return responses([{ ...binding, releaseName: lists >= 4 ? 'repinned' : binding.releaseName }])
    }
    if (path === 'resource-events') return { events: [] }
    assert.equal(path, 'resourcetree')
    trees++
    return { renderedReleases: [{ name: 'dataplane-a', targetPlane: 'dataplane', nodes: [resource('Pod', 'one')],
      renderedRelease: {
        metadata: { namespace: scope.namespace, name: 'dataplane-a' },
        spec: { owner: { componentName: scope.component, projectName: scope.project }, environmentName: scope.environment,
          targetPlane: 'dataplane', resources: [{ content: 'PRIVATE_MARKER' }] },
      } }] }
  })
  const [tree, events] = await Promise.all([host.read('tree', scope, signal), host.read('events', scope, signal)])
  assert.equal(trees, 1)
  assert.equal(lists, 2)
  assert.equal(tree.state, 'ready')
  assert.equal(events.state, 'ready')
  assert.match(JSON.stringify(tree), /environmentName/)
  assert.doesNotMatch(JSON.stringify(tree), /PRIVATE_MARKER/)
  assert.deepEqual(await host.read('tree', scope, new AbortController().signal), { state: 'unavailable' })
  assert.equal(trees, 2)
})

test('only a current accepted serving rule for the registered gateway produces a route', async () => {
  const host = 'staging-team-payments.openchoreoapis.localhost'
  const prefix = '/osp-smoke-api-http'
  const parentRef = { name: 'gateway-default', namespace: 'openchoreo-data-plane' }
  const route = (hostname: string, value: string, generation: number, backend: string) => {
    const node = resource('HTTPRoute', 'orders')
    return { ...node, object: { ...node.object,
      metadata: { ...node.object.metadata, generation, labels: {
        'openchoreo.dev/endpoint-name': 'http', 'openchoreo.dev/endpoint-visibility': 'external',
      } },
      spec: { hostnames: [hostname], parentRefs: [parentRef], rules: [{
        matches: [{ path: { type: 'PathPrefix', value } }], backendRefs: [{ name: backend }],
      }] },
      status: { parents: [{ parentRef, conditions: ['Accepted', 'ResolvedRefs'].map(type => ({
        type, status: 'True', observedGeneration: 4,
      })) }] },
    } }
  }
  const result = async (nodes: unknown[]) => from(async path =>
    path === 'release-bindings' ? responses([flatBinding()]) : {
      renderedReleases: [{ name: 'web-staging', targetPlane: 'dataplane', nodes }],
    }).read('route', scope, signal)
  for (const node of [route('other.example', prefix, 4, scope.component), route(host, prefix + '/metrics', 4, scope.component),
    route(host, prefix, 5, scope.component), route(host, prefix, 4, 'elsewhere')]) {
    assert.deepEqual(await result([node]), { state: 'empty' })
  }
  const verified = await result([route(host, prefix, 4, scope.component)])
  assert.ok('data' in verified)
  assert.deepEqual(verified.data, [{ endpoint: 'http', scheme: 'http', host, port: 19080, prefix, releaseName: 'snapshot-staging' }])
})
