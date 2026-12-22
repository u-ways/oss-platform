import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import { loadService, ServiceContent } from '../../../platform/portal/services'
import { example, observedRoute } from '../../../platform/portal/services/examples'
import { definition } from '../../../platform/portal/services/openapi'
import { fixtureHost } from '../fixture'
import { apiRows, document, gateway, http } from './api-data'
import { context, fixtures, links, observedAt, ready } from './data'
import type { Row } from './data'

async function render(entries: Row[]) {
  const host = fixtureHost(entries, links)
  const page = await loadService({ host, context, view: 'api' }, new AbortController().signal)
  return renderToStaticMarkup(<ServiceContent host={host} page={page} />)
}

const endpoint = { name: 'http', http: true, external: true }
const route = observedRoute([gateway], context, endpoint, gateway.releaseName)
const url = `${gateway.scheme}://${gateway.host}:${gateway.port}${gateway.prefix}`

test('public health and bearer greetings use only the observed route and one serving prefix', async () => {
  const { operations } = definition(JSON.stringify(document))
  const [health, greeting, create, metrics] = operations
  assert.ok(health && greeting && create && metrics)
  assert.equal(health.authentication, 'Public')
  assert.equal(greeting.authentication, 'Bearer token')
  assert.equal(greeting.parameters[0]?.name, 'name')
  assert.equal(greeting.parameters[1]?.required, false)
  const anonymous = example(health, route).command
  assert.ok(anonymous && anonymous.includes(`'${url}/health'`))
  assert.doesNotMatch(anonymous, /Bearer|token|ignored|op\.invalid/)
  const protectedRequest = example(greeting, route).command
  assert.ok(protectedRequest && protectedRequest.includes(`'${url}/greetings/capstone'`))
  assert.match(protectedRequest, /Authorization: Bearer <TOKEN>/)
  assert.doesNotMatch(protectedRequest, /NEVER_COPY|ignored/)
  assert.match(example(create, route).command ?? '', /--data '<JSON_BODY>'/)
  assert.match(example(metrics, route).reason ?? '', /blocks the metrics path/)
  const prefixed = { ...health, path: '/ledger-http/health' }
  assert.equal(example(prefixed, route).command, anonymous)
  assert.equal(example({ ...health, path: '/ledger-http-other/health' }, route).command?.includes(
    `${url}/ledger-http-other/health`), true)
  const html = await render(apiRows())
  assert.match(html, /Copy GET \/health example/)
  assert.match(html, /registered and bound definitions match/)
  assert.doesNotMatch(html, /NEVER_COPY|ignored\.invalid|op\.invalid|href="http/)
})

test('untrusted, stale, ambiguous, non-serving or cross-release routes keep definitions readable without commands', async () => {
  const invalid = [
    [], [gateway, gateway], [{ ...gateway, scheme: 'https' }], [{ ...gateway, port: gateway.port + 1 }],
    [{ ...gateway, host: `${gateway.host}.example.org` }], [{ ...gateway, host: `a@${gateway.host}` }],
    [{ ...gateway, host: gateway.host.replace('development-', 'production-') }],
    [{ ...gateway, prefix: '/ledger-http/metrics' }], [{ ...gateway, prefix: '/other' }],
    [{ ...gateway, prefix: '//example.invalid' }], [{ ...gateway, prefix: '/ledger-http?x=a' }],
    [{ ...gateway, releaseName: 'old-release' }], [{ ...gateway, endpoint: 'other' }],
    [{ ...gateway, project: 'another-project' }],
    [{ ...gateway, visibility: 'internal' }],
  ]
  for (const result of [
    ...invalid.map(ready), { state: 'unavailable' } as const, { state: 'denied' } as const,
    { state: 'stale', observedAt, data: [gateway] } as const,
  ]) {
    const html = await render(apiRows({ route: result }))
    assert.match(html, /\/greetings\/\{name\}/)
    assert.match(html, /Examples are unavailable/)
    assert.doesNotMatch(html, /curl|Copy example|ignored\.invalid/)
  }
})

test('the registered document cannot supply missing release operations or a deployment route', async () => {
  const html = await render(apiRows({}, { http: { type: 'HTTP' } }))
  assert.ok(html.includes(`href="${links('definition', context)}"`))
  assert.match(html, /Try Out/)
  assert.match(html, /release has no OpenAPI definition/)
  assert.doesNotMatch(html, /\/greetings|curl|Bearer token/)
  const hidden = await render(apiRows({ release: { state: 'denied' } }))
  assert.match(hidden, /Access denied/)
  assert.doesNotMatch(hidden, /curl|\/greetings/)
  const internal = await render(apiRows({}, { http: { ...http(), visibility: ['internal'] } }))
  assert.match(internal, /not external HTTP/)
  assert.doesNotMatch(internal, /curl/)
})

test('state-changing methods use commented templates and leave the target identifier to the developer', async () => {
  const paths = {
    '/records/{id}': {
      parameters: [
        { name: 'id', in: 'path', required: true, schema: { type: 'integer' } },
        { name: 'account', in: 'query', required: true, schema: { type: 'integer' } },
      ],
      delete: {}, post: {}, patch: {}, put: {},
    },
    '/records': { delete: {} },
  }
  const spec = { openapi: '3.1.0', paths }
  const { operations } = definition(JSON.stringify(spec))
  assert.equal(operations.length, 5)
  for (const operation of operations) {
    const { command, changesData } = example(operation, route)
    assert.ok(command && changesData)
    assert.ok(command.split('\n').every(line => line.startsWith('# ')))
    assert.ok(command.includes(`curl --request ${operation.method}`))
    if (operation.path.includes('{id}')) assert.ok(command.includes(`${url}/records/<id>?account=<account>`))
    assert.doesNotMatch(command, /records\/(1|capstone)/)
  }
  const html = await render(apiRows({}, { http: http(spec) }))
  assert.match(html, /DELETE can change data/)
})

test('a schema cannot inject path traversal, delimiters, curl globbing or shell syntax', () => {
  const operation = definition(JSON.stringify(document)).operations[0]!
  for (const path of [
    '//other.invalid', '/ledger-http/ledger-http/health', '/../next', '/./health', '/%2e%2e/next',
    '/with?query=1', '/x#y', '/x\\y', '/a//b', "/x'$(echo x)", '/$HOME', '/[0-9]', '/x\ny',
    '/metrics/results', '/ledger-http/metrics', '/greetings/{unclosed',
  ]) assert.equal(example({ ...operation, path }, route).command, undefined, path)
  for (const method of ['TRACE', 'HEAD', 'GET\nother-command']) {
    assert.equal(example({ ...operation, method, jsonBody: true }, route).command, undefined)
  }
})

test('account for gateway rewrites without exposing blocked paths or malformed operation URLs', async () => {
  const base = observedRoute([gateway], context, { ...endpoint, basePath: '/v1/' }, gateway.releaseName)
  const get = definition(JSON.stringify(document)).operations[0]!
  assert.equal(example({ ...get, path: '/v1/health' }, base).command, example(get, route).command)
  assert.match(example({ ...get, path: '/v1beta/health' }, base).command ?? '', /ledger-http\/v1beta\/health/)
  assert.equal(example({ ...get, path: '/v1/metrics' }, base).command, undefined)
  const invalid = { ...document, paths: { ...document.paths, '/bad?key=HIDDEN': { get: {} } } }
  const html = await render(apiRows({}, { http: http(invalid) }))
  assert.doesNotMatch(html, /HIDDEN/)
  assert.match(html, /Some operations could not be previewed/)
})

test('suppress examples for unreconciled, inactive or stale bindings', async () => {
  const { binding } = fixtures()
  for (const result of [
    ready({ ...binding, status: { ...binding.status, observedGeneration: 1 } }),
    ready({ ...binding, spec: { ...binding.spec, state: 'Inactive' } }),
    { state: 'stale', data: binding, observedAt } as const,
  ]) {
    const html = await render(apiRows({ binding: result }))
    assert.match(html, /current binding and release/)
    assert.doesNotMatch(html, /curl/)
  }
})

test('OpenAPI YAML supports inherited parameters and operation overrides, with synthetic required values', () => {
  const input = `openapi: 3.0.3
security: [{Unrecognised: []}]
paths:
  /entry/{id}:
    parameters:
      - {name: id, in: path, required: true, schema: {type: integer}}
      - {name: limit, in: query}
    get:
      security: []
      parameters:
        - {name: limit, in: query, required: true, schema: {type: integer, default: 77}}
    delete: {}
`
  const [get, remove] = definition(input).operations
  assert.ok(get && remove)
  assert.equal(get.parameters.length, 2)
  assert.match(example(get, route).command ?? '', /\/entry\/1\?limit=1'/)
  assert.match(example(remove, route).reason ?? '', /authentication/)
  const withRef = { ...document, paths: { '/item': { get: { parameters: [{ $ref: 'https://ignored.invalid' }] } } } }
  const unverified = definition(JSON.stringify(withRef)).operations[0]!
  assert.match(example(unverified, route).reason ?? '', /parameter/)
})

test('local parameter types, alternative authentication and combined requirements stay distinct', async () => {
  const components = {
    ...document.components,
    schemas: { Count: { type: 'integer' } },
    securitySchemes: { ...document.components.securitySchemes, Key: { type: 'apiKey', in: 'header', name: 'X-Key' } },
  }
  const count = { in: 'query', name: 'size', required: true, schema: { $ref: '#/components/schemas/Count' } }
  const paths = {
    '/public': { get: { security: [{ Key: [] }, {}], parameters: [count] } },
    '/either': { get: { security: [{ Key: [] }, { HTTPBearer: [] }] } },
    '/combined': { get: { security: [{ Key: [], HTTPBearer: [] }] } },
    '/remote': { get: { parameters: [{ ...count, schema: { $ref: 'https://ignored.invalid/shape' } }] } },
  }
  const spec = { openapi: '3.0.3', paths, components }
  const [optional, either, combined, remote] = definition(JSON.stringify(spec)).operations
  assert.ok(optional && either && combined && remote)
  assert.equal(optional.authentication, 'Optional authentication')
  assert.match(example(optional, route).command ?? '', /public\?size=1/)
  assert.doesNotMatch(example(optional, route).command ?? '', /Bearer|X-Key/)
  assert.equal(either.authentication, 'API key or Bearer token')
  assert.match(example(either, route).command ?? '', /Bearer <TOKEN>/)
  assert.equal(combined.authentication, 'API key and Bearer token')
  assert.equal(example(combined, route).command, undefined)
  assert.equal(example(remote, route).command, undefined)
  const blocked = await render(apiRows({}, { http: http({ ...spec, paths: { '/combined': paths['/combined'] } }) }))
  assert.match(blocked, /Review the authentication requirements/)
  assert.doesNotMatch(blocked, /Copy a request|Copy example|X-Key/)
  const empty = await render(apiRows({}, { http: http({ ...spec, paths: {} }) }))
  assert.match(empty, /No operations are listed/)
  assert.doesNotMatch(empty, /Copy a request|Copy example/)
})

test('malformed documents, aliases, duplicate keys and large payloads fail without revealing parser details', () => {
  for (const input of [
    'not OpenAPI', 'openapi: 3.0.1\npaths: [', 'openapi: 3.1.0\npaths: {}\npaths: {}',
    'openapi: 3.1.0\nalias: &secret HIDDEN\npaths:\n  /test:\n    get: {description: *secret}',
    'HIDDEN'.repeat(90000),
  ]) {
    const result = definition(input)
    assert.deepEqual(result.operations, [])
    assert.doesNotMatch(result.notice ?? '', /HIDDEN|secret|alias|line \d+/)
  }
})
