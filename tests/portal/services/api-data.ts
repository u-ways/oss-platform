import { appsGateway } from '../../../platform/portal/gateway'
import { context, fixtures, ready, serviceRows } from './data'
import type { Replies } from './data'

export const gateway = {
  endpoint: 'http', host: `${context.environment}-${context.namespace}${appsGateway.suffix}`,
  port: appsGateway.port, scheme: appsGateway.scheme, prefix: '/ledger-http',
  releaseName: fixtures().release.metadata.name,
}
export const document = {
  openapi: '3.1.0',
  servers: [{ url: 'https://ignored.invalid' }],
  components: {
    securitySchemes: { HTTPBearer: { type: 'http', scheme: 'bearer' } },
    parameters: { Recipient: { name: 'name', in: 'path', required: true, schema: { type: 'string' } } },
  },
  security: [{ HTTPBearer: [] }],
  paths: {
    '/health': { get: { security: [], servers: [{ url: 'https://op.invalid' }] } },
    '/greetings/{name}': {
      parameters: [{ $ref: '#/components/parameters/Recipient' }],
      get: { parameters: [{ in: 'query', name: 'locale', example: 'NEVER_COPY' }] },
    },
    '/greetings': { post: { requestBody: { required: true, content: { 'application/json': {} } } } },
    '/metrics': { get: { security: [] } },
  },
}

export function http(content: unknown = document) {
  return {
    type: 'HTTP', visibility: ['external'], port: 8080,
    schema: { type: 'openapi', content: typeof content === 'string' ? content : JSON.stringify(content) },
  }
}

export function apiRows(override: Replies = {}, endpoints: Record<string, unknown> = { http: http() }) {
  const { release } = fixtures()
  const workload = { ...release.spec.workload, endpoints }
  return serviceRows(context, {
    release: ready({ ...release, spec: { ...release.spec, workload } }),
    workload: ready({
      metadata: { namespace: context.namespace, name: 'ledger-workload' },
      spec: { owner: release.spec.owner, endpoints: { http: http() } },
    }),
    route: ready([gateway]),
    ...override,
  })
}
