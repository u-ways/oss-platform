import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Read } from '../../platform/portal/access'
import { developmentTarget } from '../../platform/portal/DevelopmentConsole'
import { appsGateway } from '../../platform/portal/gateway'
import { developmentRequest, pinOpenApi } from '../../platform/portal/httpTarget'
import { boundRelease, directory, exampleComponent, exampleEntities, flatBinding, scope } from './example'

const dev = { ...scope, environment: 'development' }
const gateway = {
  scheme: appsGateway.scheme, port: appsGateway.port,
  host: `development-${dev.namespace}${appsGateway.suffix}`, path: `/${scope.component}-http`,
}
const url = `${gateway.scheme}://${gateway.host}:${gateway.port}${gateway.path}`
const external = { name: 'http', externalURLs: { public: gateway } }
const deployed = { ...flatBinding(dev), endpoints: [external] }
const entity = exampleEntities().api

function select(items: unknown[], { permitted = true, visibility = 'external', type = 'HTTP', api = entity } = {}) {
  const read: Read = async (path, query) => {
    if (path === 'evaluate-with-context') return { allowed: permitted && query.environment === 'development' }
    if (path === 'platform-resource/definition') return { success: true, data: exampleComponent() }
    if (path === 'release-bindings') return { success: true, data: { items } }
    if (path === 'component-release') {
      const data = boundRelease(dev, deployed.releaseName)
      Object.assign(data.spec.workload.endpoints.http, {
        type, visibility: [visibility], schema: { type: api.spec.type, content: 'fixture' },
      })
      return { success: true, data }
    }
    throw new Error('No other route evidence')
  }
  return developmentTarget({ entity: api, directory: directory(scope), read, registry: {} }, new AbortController().signal)
}

test('native consoles ignore the first deployment and require one public route for the exact development API', async () => {
  const staging = { ...flatBinding(), endpoints: [{ ...external, externalURLs: { public: {
    ...gateway, host: gateway.host.replace('development', 'staging'),
  } } }] }
  const target = { url, service: scope.component, endpoint: 'http', release: deployed.releaseName }
  assert.deepEqual(await select([staging, deployed]), target)
  const graphql = { ...entity, spec: { ...entity.spec, type: 'graphql' } }
  assert.deepEqual(await select([deployed], { type: 'GraphQL', api: graphql }), target)
  for (const items of [
    [staging], [deployed, deployed], [{ ...deployed, conditions: [] }],
    [{ ...deployed, endpoints: [external, external] }], [{ ...deployed, endpoints: staging.endpoints }],
    [{ ...deployed, endpoints: [{ ...external, name: 'admin' }] }],
  ]) assert.equal(await select(items), undefined)
  assert.equal(await select([deployed], { permitted: false }), undefined)
  assert.equal(await select([deployed], { visibility: 'internal' }), undefined)
  assert.equal(await select([deployed], { type: 'GraphQL' }), undefined)
})

test('the interactive copy pins OpenAPI 3 and Swagger 2 and excludes alternate servers and remote definitions', () => {
  const servers = [{ url: 'https://production.example' }]
  const document = pinOpenApi({
    openapi: '3.1.0', servers,
    paths: { '/health': { servers, get: { servers } } },
    components: {
      securitySchemes: { auth: { type: 'openIdConnect', openIdConnectUrl: servers[0].url } },
      schemas: { response: { properties: { servers: { type: 'array' } } } },
    },
  }, url)!
  assert.doesNotMatch(document, /production/)
  assert.deepEqual(JSON.parse(document).servers, [{ url }])
  assert.deepEqual(JSON.parse(document).components.schemas.response.properties.servers, { type: 'array' })
  const swagger = JSON.parse(pinOpenApi({
    swagger: '2.0', host: 'production.example', schemes: ['https'], paths: { '/health': { get: { schemes: ['https'] } } },
  }, url)!)
  assert.equal(swagger.host, new URL(url).host)
  assert.equal(swagger.basePath, gateway.path)
  assert.deepEqual(swagger.schemes, [gateway.scheme])
  assert.equal(swagger.paths['/health'].get.schemes, undefined)
  assert.equal(pinOpenApi({ openapi: 'unsupported', paths: {} }, url), undefined)
  assert.throws(() => pinOpenApi({ openapi: '3.0.1', paths: { '/': { $ref: servers[0].url } } }, url))
})

test('the last HTTP check rejects another environment, prefix escape and internal metrics and disables every redirect', () => {
  const request = developmentRequest({ url: url + '/greetings/James%20Smith?a=1', headers: { Accept: 'application/json' } },
    url, { 'X-Test': 'fixture' })
  assert.equal(request.redirect, 'error')
  assert.equal(request.credentials, 'omit')
  assert.deepEqual(request.headers, { Accept: 'application/json', 'X-Test': 'fixture' })
  for (const other of [
    url.replace('development', 'production'), url + '-other/health', url + '/../admin', url + '/%2e%2e/admin',
    url + '/%252e%252e/admin', url + '/%5cadmin', url + '/%2fadmin', url + '/metrics', 'https://example.org/',
  ]) assert.throws(() => developmentRequest({ url: other }, url, {}))
})
