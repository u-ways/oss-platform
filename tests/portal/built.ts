import { existsSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'
import type { Page } from 'playwright-core'
import { kinds } from '../../platform/portal/catalogue'
import { appsGateway } from '../../platform/portal/gateway'
import { boundRelease, boundTree, exampleComponent, flatBinding, partner, rawList, scope } from './example'
import { broker, receiptComponent, receiptWorkload, selectedClient } from './receipts'

const openApi = JSON.stringify({
  openapi: '3.0.0', info: { title: 'Example', version: '1' },
  paths: { '/health': { get: { responses: { 200: {
    description: 'Healthy',
    content: { 'application/json': { schema: { type: 'object', properties: { status: { type: 'string' } } } } },
  } } } } },
})

// Exercise the actual Backstage bundle, including the native sign-in and catalogue
// components. Every request is intercepted inside a fresh offline context.
export async function compiledPortal(page: Page, variant: 'stock' | 'dist' = 'dist', receipts = false,
                                     schema = { type: 'openapi', content: openApi }) {
  const dist = join(process.cwd(), '.render/portal', variant)
  if (!existsSync(join(dist, 'index.html'))) throw new Error('Run just build-portal first')
  const html = readFileSync(dist + '.html', 'utf8')
  const origin = 'https://portal.test'
  const identity = { type: 'user', userEntityRef: 'user:default/reader', ownershipEntityRefs: ['user:default/reader'] }
  const loggedIn = {
    profile: { displayName: 'Fixture' },
    providerInfo: { scope: 'openid profile email', accessToken: 'fixture-only', expiresInSeconds: 3600 },
    backstageIdentity: { token: 'fixture-only', expiresInSeconds: 3600, identity },
  }
  const rows = kinds.flatMap(kind => [scope, partner].flatMap(selected => rawList(kind, selected)))
  if (receipts) {
    rows.push(...JSON.parse(readFileSync(join(dist, '../receipts.json'), 'utf8')))
    for (const kind of ['group', 'system', 'environment'] as const) rows.push(...rawList(kind, broker))
  }
  const all = rows
    .map(value => {
      const entity = value as { kind: string, metadata: { name: string, namespace: string }, spec?: { type?: string } }
      const ref = `${entity.kind.toLowerCase()}:${entity.metadata.namespace}/${entity.metadata.name}`
      const spec = entity.kind === 'API' && entity.spec?.type === 'openapi'
        ? { ...entity.spec, type: schema.type, definition: schema.content } : entity.spec
      return { ref, entity: { apiVersion: 'backstage.io/v1alpha1', ...entity, spec,
        metadata: { ...entity.metadata, uid: ref.replace(/[:/]/g, '-') } } }
    })
  const template = JSON.parse(readFileSync(join(dist, '../namespace.json'), 'utf8'))
  const templateRef = 'template:default/' + template.metadata.name
  const state = { session: false, authenticatedCatalogueReads: 0, stars: [] as string[],
    redirects: [] as string[], schemaReads: 0, deployed: false, hidden: new Set<string>() }
  const visible = () => all.filter(item => !state.hidden.has(item.ref))
  const match = (ref: string) => ref.toLowerCase() === templateRef
    ? template : visible().find(item => item.ref === ref.toLowerCase())?.entity
  page.setDefaultTimeout(15000)
  await page.route('**/*', async route => {
    const request = route.request()
    const url = new URL(request.url())
    if (url.origin !== origin) return route.abort()
    const path = url.pathname
    if (!path.startsWith('/api/')) {
      if (request.isNavigationRequest()) return route.fulfill({ contentType: 'text/html', body: html })
      const resource = join(dist, path)
      if (relative(dist, resource).startsWith('..') || !existsSync(resource)) return route.abort()
      return route.fulfill({ path: resource })
    }
    const respond = (json: unknown, status = 200) => route.fulfill({ json, status })
    if (path === '/api/auth/openchoreo-auth/start') {
      const query = url.searchParams
      const to = query.get('redirectUrl')
      if (!to || new URL(to).origin !== origin || query.get('flow') !== 'redirect' ||
          query.get('origin') !== origin || !query.get('scope')?.includes('openid')) return route.abort()
      state.redirects.push(to)
      state.session = true
      // Playwright only routes the first request of a redirect chain. Return
      // through a same-origin document so the next navigation is also offline.
      const target = JSON.stringify(to).replaceAll('<', '\\u003c')
      return route.fulfill({ contentType: 'text/html', body: `<script>location.replace(${target})</script>` })
    }
    if (path === '/api/auth/openchoreo-auth/refresh') return state.session ? respond(loggedIn) : respond({}, 401)
    if (!state.session) return respond({}, 401)
    if (path.endsWith('/.backstage/auth/v1/cookie')) return respond({ expiresAt: new Date(Date.now() + 3600000).toISOString() })
    if (path === '/api/permission/authorize') {
      const items = request.postDataJSON().items as { id: string }[]
      return respond({ items: items.map(({ id }) => ({ id, result: 'ALLOW' })) })
    }
    if (path === '/api/permission/evaluate-with-context') return respond({ allowed: true })
    if (path === '/api/openchoreo-observability-backend/resolve-urls') return respond({ observerUrl: origin })
    if (path === '/api/v1/metrics/query') {
      const { searchScope, endTime, step, metric } = request.postDataJSON()
      if (searchScope?.namespace !== scope.namespace || searchScope?.environment !== scope.environment ||
          searchScope?.component !== scope.component || searchScope?.project !== scope.project ||
          step !== '15s' || metric !== 'resource') return respond({}, 403)
      return respond({ cpuUsage: [{ timestamp: endTime, value: 0.025 }], memoryUsage: [{ timestamp: endTime, value: 67108864 }] })
    }
    if (path === `/api/scaffolder/v2/templates/default/template/${template.metadata.name}/parameter-schema`) {
      state.schemaReads++
      return respond({
        title: template.metadata.title, description: template.metadata.description,
        steps: template.spec.parameters.map((schema: { title: string }) => ({ title: schema.title, schema })),
        formDecorators: template.spec.formDecorators,
      })
    }
    if (path === '/api/user-settings/multiget') {
      const items = request.postDataJSON().items as { key: string }[]
      return respond({ items: items.map(({ key }) => key === 'entityRefs' ? { value: state.stars } : null) })
    }
    if (path === '/api/user-settings/buckets/default.starredEntities/keys/entityRefs' && request.method() === 'PUT') {
      state.stars = request.postDataJSON().value
      return respond({ value: state.stars })
    }
    if (path === '/api/catalog/entities/by-query') {
      if (request.headers()['x-openchoreo-token'] === 'fixture-only' && request.headers().authorization) state.authenticatedCatalogueReads++
      const filter = url.searchParams.get('filter')?.toLowerCase()
      const kind = filter?.split(',')[0].split('=')[1]
      if (kind === 'template') return respond({ items: [template], totalItems: 1, pageInfo: {} })
      const items = filter === 'kind=api,metadata.namespace=team-payments,metadata.name=payment-receipts'
        ? [match('api:team-payments/payment-receipts')].filter(Boolean)
        : visible().filter(item => !kind || item.entity.kind.toLowerCase() === kind).map(item => item.entity)
      return respond({ items, totalItems: items.length, pageInfo: {} })
    }
    if (path === '/api/catalog/entities/by-refs') {
      const refs = request.postDataJSON().entityRefs as string[]
      return respond({ items: refs.map(ref => match(ref) ?? null) })
    }
    if (path.startsWith('/api/catalog/entities/by-name/')) {
      const [kind, ns, name, part] = path.split('/').slice(5)
      const ref = `${kind}:${ns}/${name}`
      const entity = match(ref)
      if (part === 'ancestry' && entity) return respond({ rootEntityRef: ref, items: [{ entity, parentEntityRefs: [] }] })
      return entity ? respond(entity) : respond({}, 404)
    }
    if (path === '/api/catalog/entity-facets') return respond({ facets: { kind: kinds.map(value => ({ value, count: 2 })) } })
    if (path === '/api/catalog/entities') return respond([])
    const client = receipts ? selectedClient(url.searchParams) : undefined
    if (client && state.hidden.has(`component:${client.namespace}/${client.component}`)) return respond({}, 403)
    const selected = client ?? (url.searchParams.get('namespaceName') === partner.namespace ? partner : scope)
    const publicEndpoint = (environment: string) => [{ name: 'http', externalURLs: { public: {
      scheme: appsGateway.scheme, port: appsGateway.port, host: `${environment}-${scope.namespace}${appsGateway.suffix}`,
      path: `/${scope.component}-http`,
    } } }]
    const endpoints = state.deployed && selected === scope ? publicEndpoint(selected.environment) : []
    if (path === '/api/openchoreo/deploy') return respond(state.deployed && !client ? [{
      name: 'Staging', resourceName: 'staging', bindingName: flatBinding(selected).name,
      deployment: { status: 'Ready', releaseName: flatBinding(selected).releaseName }, endpoints,
    }] : [])
    if (path === '/api/openchoreo/platform-resource/definition') return respond({
      success: true, data: client ? receiptComponent(client) : exampleComponent(selected),
    })
    if (client && path === '/api/openchoreo/workload') return respond(receiptWorkload(client))
    if (path === '/api/openchoreo/release-bindings') {
      const items = client ? [] : [{ ...flatBinding(selected), endpoints }]
      if (receipts && endpoints.length) items.push({
        ...flatBinding({ ...scope, environment: 'development' }), endpoints: publicEndpoint('development'),
      })
      return respond({ success: true, data: { items } })
    }
    if (path === '/api/openchoreo/component-release') {
      const data = boundRelease(selected, url.searchParams.get('releaseName')!)
      if (endpoints.length) Object.assign(data.spec.workload.endpoints.http, { schema })
      return respond({ success: true, data })
    }
    if (path === '/api/openchoreo/component-releases') {
      if (client) return respond({ success: true, data: { items: [] } })
      const release = boundRelease(selected, flatBinding(selected).releaseName)
      return respond({ success: true, data: { items: [{
        ...release, metadata: { ...release.metadata, creationTimestamp: '2026-03-19T08:30:00Z' },
      }] } })
    }
    if (path === '/api/openchoreo/resourcetree') return respond(boundTree(selected, url.searchParams.get('releaseBindingName')!))
    if (path === '/api/openchoreo/resource-events') return respond({ events: [] })
    if (path === '/api/openchoreo/component' || path === '/api/openchoreo/project') return respond({ uid: 'fixture-id' })
    return respond({}, 404)
  })
  return state
}
