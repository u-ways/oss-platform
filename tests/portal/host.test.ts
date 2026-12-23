import { test } from 'node:test'
import assert from 'node:assert/strict'
import { connect, ReadError, type Connection, type Read } from '../../platform/portal/access'
import { releaseAccess } from '../../platform/portal/bindings'
import { entry, listing, providedBy } from '../../platform/portal/catalogue'
import { createHost } from '../../platform/portal/host'
import { register } from '../../platform/portal/registry'
import { parseWork, servicePath, workPath } from '../../platform/portal/routes'
import { boundTree, directory, exampleComponent, exampleEntities, flatBinding, observedAt, partner, resource, scope } from './example'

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
  assert.deepEqual(await host.read('requests', scope, signal), { state: 'unavailable' })
  assert.deepEqual(await host.read('metrics', scope, signal), { state: 'denied' })
  for (const source of ['builds', 'history'] as const)
    assert.deepEqual(await host.read(source, partner, signal), { state: 'denied' })
  assert.equal(calls, 0)
})

test('the caller can only query Observer for the selected environment and a ten-minute window', async () => {
  let user = 'one'
  let calls = 0
  let sample = ''
  const connection: Connection = {
    origin: 'https://portal.test', identity: async () => user, discover: async () => assert.fail(),
    fetch: async () => assert.fail(),
    async metrics(context, start, end) {
      calls++
      assert.deepEqual(context, scope)
      assert.equal(Date.parse(end) - Date.parse(start), 600_000)
      sample = end
      return { cpuUsage: { cpuUsage: [
        { timestamp: observedAt, value: 9 }, { timestamp: end, value: 0, private: 'discard' },
      ] }, memoryUsage: { memoryUsage: [{ timestamp: end, value: -1 }] } }
    },
  }
  const read = connect(connection, user, () => {})
  const host = createHost(read, current, registry, scope, allowed, { metrics: true })
  assert.deepEqual(await host.read('metrics', { ...scope, environment: 'development' }, signal), { state: 'denied' })
  assert.equal(calls, 0)
  const usage = await host.read('metrics', scope, signal)
  assert.ok('data' in usage)
  assert.deepEqual(usage.data, { cpuUsage: { cpuUsage: [{ timestamp: sample, value: 0 }] }, memoryUsage: { memoryUsage: [] } })
  connection.metrics = async () => ({ cpuUsage: { cpuUsage: [] }, memoryUsage: { memoryUsage: [] } })
  assert.deepEqual(await host.read('metrics', scope, signal), { state: 'empty' })
  connection.metrics = async () => { user = 'two'; return {} }
  assert.deepEqual(await host.read('metrics', scope, signal), { state: 'denied' })
})

test('binding comparison sends only names and validated external routes, never env values or denial messages', async () => {
  const hidden = 'PRIVATE_MARKER'
  const row = (environment: string) => ({
    ...flatBinding({ ...scope, environment }),
    workloadOverrides: { container: { env: [{ key: 'MODE', value: hidden + environment }] } },
    conditions: [{ type: 'Ready', status: 'True', message: hidden }],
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
  const route = (hostname: string, value: string, generation: number, backend: string, group = '',
                 parent: object = {}, accepted: object = parent) => {
    const node = resource('HTTPRoute', 'orders')
    return { ...node, object: { ...node.object,
      metadata: { ...node.object.metadata, generation, labels: {
        'openchoreo.dev/endpoint-name': 'http', 'openchoreo.dev/endpoint-visibility': 'external',
      } },
      spec: { hostnames: [hostname], parentRefs: [{ ...parentRef, ...parent }], rules: [{
        matches: [{ path: { type: 'PathPrefix', value } }], backendRefs: [{ name: backend, group }],
      }] },
      status: { parents: [{ parentRef: { ...parentRef, ...accepted }, conditions: ['Accepted', 'ResolvedRefs'].map(type => ({
        type, status: 'True', observedGeneration: 4,
      })) }] },
    } }
  }
  const result = async (nodes: unknown[]) => from(async path =>
    path === 'release-bindings' ? responses([flatBinding()]) : {
      renderedReleases: [{ name: 'web-staging', targetPlane: 'dataplane', nodes }],
    }).read('route', scope, signal)
  for (const node of [route('other.example', prefix, 4, scope.component), route(host, prefix + '/metrics', 4, scope.component),
    route(host, prefix, 5, scope.component), route(host, prefix, 4, 'elsewhere'),
    route(host, prefix, 4, scope.component, 'external.example'),
    ...[{ group: 'other.example' }, { kind: 'Service' }, { port: 443 }, { sectionName: 'other' }].flatMap(ref => [
      route(host, prefix, 4, scope.component, '', ref, {}), route(host, prefix, 4, scope.component, '', {}, ref),
    ])]) {
    assert.deepEqual(await result([node]), { state: 'empty' })
  }
  const verified = await result([route(host, prefix, 4, scope.component)])
  assert.ok('data' in verified)
  assert.deepEqual(verified.data, [{ endpoint: 'http', scheme: 'http', host, port: 19080, prefix, releaseName: 'snapshot-staging' }])
})

test('only the kgateway replacement of the isolated metrics match leaves the serving rule usable', async () => {
  const host = 'staging-team-payments.openchoreoapis.localhost'
  const prefix = '/osp-smoke-api-http'
  const parentRef = { name: 'gateway-default', namespace: 'openchoreo-data-plane' }
  const blocked = { matches: [{ path: { type: 'PathPrefix', value: prefix + '/metrics' } }] }
  const serving = {
    matches: [{ path: { type: 'PathPrefix', value: prefix } }],
    backendRefs: [{ group: '', kind: 'Service', name: scope.component, port: 8080, weight: 1 }],
    filters: [{ type: 'URLRewrite', urlRewrite: { path: { type: 'ReplacePrefixMatch', replacePrefixMatch: '/' } } },
      { type: 'CORS' }],
  }
  const rejected = { type: 'Accepted', status: 'False', observedGeneration: 1, reason: 'RouteRuleReplaced',
    message: 'Replaced Rule (0): no action specified' }
  const resolved = { type: 'ResolvedRefs', status: 'True', observedGeneration: 1 }
  const parent = { controllerName: 'kgateway.dev/kgateway', parentRef, conditions: [rejected, resolved] }
  const fixture = (rules: unknown[], parents: unknown[]) => {
    const node = resource('HTTPRoute', 'external')
    const route = { ...node, group: 'gateway.networking.k8s.io', object: { ...node.object,
      metadata: { ...node.object.metadata, generation: 1, labels: {
        'openchoreo.dev/endpoint-name': 'http', 'openchoreo.dev/endpoint-visibility': 'external',
      } },
      spec: { parentRefs: [parentRef], hostnames: [host], rules },
      status: { parents },
    } }
    const endpoints = [{ name: 'http', externalURLs: { http: { host, port: 19080, scheme: 'http', path: prefix + '/metrics' } } }]
    return from(async path => path === 'release-bindings' ? responses([{ ...flatBinding(), endpoints }]) : {
      renderedReleases: [{ name: 'web-staging', targetPlane: 'dataplane', nodes: [route] }],
    })
  }
  const current = fixture([blocked, serving], [parent])
  const result = await current.read('route', scope, signal)
  assert.ok('data' in result)
  assert.deepEqual(result.data, [{ endpoint: 'http', host, port: 19080, scheme: 'http', prefix, releaseName: 'snapshot-staging' }])
  assert.doesNotMatch(JSON.stringify(await current.read('tree', scope, signal)), /no action specified/)
  for (const rules of [[serving], [serving, blocked], [blocked, serving, serving],
    [{ ...blocked, backendRefs: serving.backendRefs }, serving], [blocked, { ...serving, matches: blocked.matches }],
    [blocked, { ...serving, filters: [{ type: 'URLRewrite', urlRewrite: {
      path: { type: 'ReplacePrefixMatch', replacePrefixMatch: '/other' },
    } }] }],
    [blocked, { ...serving, backendRefs: [{ name: 'foreign' }] }],
    [blocked, { ...serving, backendRefs: [...serving.backendRefs, ...serving.backendRefs] }]]) {
    assert.deepEqual(await fixture(rules, [parent]).read('route', scope, signal), { state: 'empty' })
  }
  for (const parents of [[parent, parent], [{ ...parent, controllerName: 'other' }],
    [{ ...parent, conditions: [rejected, { ...resolved, status: 'False' }] }],
    [{ ...parent, conditions: [rejected, { ...resolved, observedGeneration: 0 }] }],
    ...[{ message: 'Replaced Rule (1): no action specified' }, { message: 'PRIVATE_MARKER' },
      { reason: 'NotAllowedByListeners' }, { observedGeneration: 0 }].map(override =>
      [{ ...parent, conditions: [{ ...rejected, ...override }, resolved] }])]) {
    assert.deepEqual(await fixture([blocked, serving], parents).read('route', scope, signal), { state: 'empty' })
  }
})

test('separate per-source timers cannot combine an old binding with a new release', async () => {
  let releaseName = 'first'
  let reads = 0
  const host = from(async path => {
    if (path === 'platform-resource/definition') return { success: true, data: exampleComponent() }
    if (path === 'release-bindings') return responses([{ ...flatBinding(), releaseName }])
    reads++
    throw new ReadError()
  })
  const read = (source: 'binding' | 'component' | 'release' | 'tree') =>
    host.read(source, scope, new AbortController().signal)
  assert.equal((await read('binding')).state, 'ready')
  releaseName = 'second'
  assert.deepEqual(await read('release'), { state: 'unavailable' })
  assert.deepEqual(await read('tree'), { state: 'unavailable' })
  assert.equal(reads, 0)
  await read('component')
  assert.match(JSON.stringify(await read('binding')), /second/)
})

test('unusable repository and path evidence stays distinct from absence without forwarding it', async () => {
  const unsafe = 'PRIVATE_MARKER?query=value'
  const host = from(async path => {
    if (path === 'platform-resource/definition') {
      const component = exampleComponent()
      component.metadata.annotations['github.com/project-slug'] = unsafe
      return { success: true, data: component }
    }
    return {
      metadata: { namespace: scope.namespace, name: 'workload' },
      spec: {
        owner: { componentName: scope.component, projectName: scope.project },
        source: { repository: unsafe },
        endpoints: { good: { basePath: '/v1.1' }, unsafe: { basePath: '/a/../b' }, omitted: {} },
        dependencies: { resources: [{ ref: 'store', fileBindings: { secret: unsafe } }, { ref: unsafe }] },
      },
    }
  })
  const identity = await host.read('component', scope, signal)
  const result = await host.read('workload', scope, signal)
  assert.match(JSON.stringify(identity), /"github.com\/project-slug":null/)
  assert.doesNotMatch(JSON.stringify([identity, result]), /PRIVATE_MARKER|fileBindings|a\/\.\./)
  assert.ok('data' in result)
  const { spec } = result.data as { spec: {
    endpoints: Record<string, { basePath?: string }>, source: { repository: unknown }, dependencies: { resources: unknown },
  } }
  assert.equal(spec.endpoints.good.basePath, '/v1.1')
  assert.equal(spec.endpoints.unsafe.basePath, null)
  assert.equal(spec.endpoints.omitted.basePath, undefined)
  assert.equal(spec.source.repository, null)
  assert.deepEqual(spec.dependencies.resources, [{ ref: 'store' }])
})

test('deadline or cancellation interrupts discovery, identity, transport and response decoding', async () => {
  for (const phase of ['discover', 'identity', 'fetch', 'json']) {
    const controller = new AbortController()
    const hang = () => {
      controller.abort()
      return new Promise<never>(() => {})
    }
    const read = connect({
      origin: 'https://portal.test',
      discover: async () => phase === 'discover' ? hang() : '/api',
      identity: async () => phase === 'identity' ? hang() : 'one',
      fetch: async () => phase === 'fetch' ? hang() : Object.assign(Response.json({}), { json: hang }),
    }, 'one', () => {})
    await assert.rejects(read('workload', {}, controller.signal), { name: 'AbortError' })
  }
  let user = 'one'
  let invalidated = false
  const read = connect({
    origin: 'https://portal.test', identity: async () => user, discover: async () => '/api',
    fetch: async () => { user = 'two'; return new Response(null, { status: 503 }) },
  }, 'one', () => { invalidated = true })
  await assert.rejects(read('workload', {}, signal), { state: 'denied' })
  assert.equal(invalidated, true)
})

test('refresh rechecks every environment and invalidates a changed selector before serving bindings', async () => {
  let changes = 0
  let reads = 0
  const decisions = new Map<string, boolean>([['staging', true], ['development', true]])
  const read: Read = async (path, query) => {
    if (path === 'platform-resource/definition') return { success: true, data: exampleComponent() }
    if (path === 'evaluate-with-context') return { allowed: decisions.get(query.environment) }
    reads++
    return responses([flatBinding(), flatBinding({ ...scope, environment: 'production' })])
  }
  const access = await releaseAccess(read, current, entry(exampleEntities().component, 'component')!, signal)
  const host = createHost(read, current, registry, scope, access, {}, () => { changes++ })
  const production = { ...scope, environment: 'production' }
  assert.equal((await host.read('component', scope, signal)).state, 'ready')
  assert.equal((await host.read('binding', scope, signal)).state, 'ready')
  assert.equal((await host.read('binding', production, signal)).state, 'unavailable')
  decisions.set('production', true)
  await host.read('component', scope, signal)
  assert.equal(changes, 1)
  assert.ok(host.href('compare', production))
  assert.equal((await host.read('binding', production, signal)).state, 'ready')
  decisions.set('staging', false)
  const [service, binding] = await Promise.all([host.read('component', scope, signal), host.read('binding', scope, signal)])
  assert.equal(changes, 2)
  assert.equal(host.href('service', scope), undefined)
  assert.equal(service.state, 'denied')
  assert.equal(binding.state, 'denied')
  assert.equal(reads, 2)
})

test('a previous generation cannot make a new binding ready, suspended, rejected or serving', async () => {
  const old = [
    { type: 'Ready', status: 'True', observedGeneration: 1 },
    { type: 'ResourcesReady', status: 'True', reason: 'ReadyWithSuspendedResources', observedGeneration: 1 },
    { type: 'ReleaseSynced', status: 'False', reason: 'AdmissionDenied', observedGeneration: 1 },
  ]
  const row = { ...flatBinding(), status: 'NotReady', conditions: old,
    endpoints: [{ name: 'http', externalURLs: { http: {
      host: 'staging-team-payments.openchoreoapis.localhost', scheme: 'http', port: 19080, path: '/osp-smoke-api-http',
    } } }] }
  let requests = 0
  const host = from(async path => {
    requests++
    assert.equal(path, 'release-bindings')
    return responses([row])
  })
  const binding = await host.read('binding', scope, signal)
  assert.equal(binding.state, 'ready')
  assert.match(JSON.stringify(binding), /"conditions":\[\]/)
  for (const source of ['tree', 'route', 'rollout', 'analysis', 'events'] as const) {
    assert.deepEqual(await host.read(source, scope, signal), { state: 'unavailable' })
  }
  assert.equal(requests, 1)
  const confirmed = from(async () => responses([{ ...row, status: 'Ready', conditions: [
    ...old.slice(1), { type: 'Ready', status: 'True', observedGeneration: 2 },
  ] }]))
  const now = JSON.stringify(await confirmed.read('binding', scope, signal))
  assert.match(now, /"observedGeneration":2/)
  assert.doesNotMatch(now, /Suspended|AdmissionDenied/)
})

test('the safe tree preserves absent parents and skips event identities also found in another plane', async () => {
  const tree = boundTree(scope, 'web-staging')
  const pod = tree.renderedReleases[0].nodes[2]
  const calls: string[] = []
  const host = from(async (path, query) => {
    if (path === 'release-bindings') return responses([flatBinding()])
    if (path === 'resourcetree') return { renderedReleases: [
      ...tree.renderedReleases, { targetPlane: 'observabilityplane', nodes: [{ ...pod, uid: 'other-uid' }] },
    ] }
    calls.push(query.kind)
    return { events: [] }
  })
  const result = await host.read('tree', scope, signal)
  assert.ok('data' in result)
  const { renderedReleases } = result.data as typeof tree
  const projected = renderedReleases[0].nodes[2]
  assert.ok('createdAt' in projected)
  assert.equal(projected.createdAt, observedAt)
  assert.equal('parentRefs' in projected && projected.parentRefs !== undefined, false)
  assert.equal(projected.object.metadata.ownerReferences[0].kind, 'ReplicaSet')
  assert.doesNotMatch(JSON.stringify(result), /other-uid/)
  assert.equal((await host.read('events', scope, signal)).state, 'ready')
  assert.deepEqual(calls.sort(), ['Deployment', 'ReplicaSet'])
})
