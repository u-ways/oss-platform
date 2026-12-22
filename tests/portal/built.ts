import { existsSync, readFileSync } from 'node:fs'
import { join, relative } from 'node:path'
import type { Page } from 'playwright-core'
import { kinds } from '../../platform/portal/catalogue'
import { boundRelease, boundTree, exampleComponent, flatBinding, partner, rawList, scope } from './example'

// Exercise the actual Backstage bundle, including the native sign-in and catalogue
// components. Every request is intercepted inside a fresh offline context.
export async function compiledPortal(page: Page) {
  const dist = join(process.cwd(), '.render/portal/dist')
  if (!existsSync(join(dist, 'index.html'))) throw new Error('Run just build-portal first')
  const origin = 'https://portal.test'
  const identity = { type: 'user', userEntityRef: 'user:default/reader', ownershipEntityRefs: ['user:default/reader'] }
  const loggedIn = {
    profile: { displayName: 'Fixture' },
    providerInfo: { scope: 'openid profile email', accessToken: 'fixture-only', expiresInSeconds: 3600 },
    backstageIdentity: { token: 'fixture-only', expiresInSeconds: 3600, identity },
  }
  const all = kinds.flatMap(kind => [scope, partner].flatMap(selected => rawList(kind, selected)))
    .map(value => {
      const entity = value as { kind: string, metadata: { name: string, namespace: string }, spec?: object }
      const ref = `${entity.kind.toLowerCase()}:${entity.metadata.namespace}/${entity.metadata.name}`
      const spec = entity.kind === 'API' ? { ...entity.spec, definition:
        'openapi: 3.0.0\ninfo: {title: Example, version: "1"}\npaths: {}' } : entity.spec
      return { ref, entity: { apiVersion: 'backstage.io/v1alpha1', ...entity, spec,
        metadata: { ...entity.metadata, uid: ref.replace(/[:/]/g, '-') } } }
    })
  const match = (ref: string) => all.find(item => item.ref === ref.toLowerCase())?.entity
  const state = { session: false, authenticatedCatalogueReads: 0, stars: [] as string[] }
  page.setDefaultTimeout(15000)
  const navigation = JSON.parse(readFileSync(join(dist, '../navigation.json'), 'utf8'))
  await page.addInitScript(({ baseUrl, navigation }) => {
    Object.assign(window, { __APP_CONFIG__: {
      app: { baseUrl, title: 'OpenChoreo Portal', ...navigation, support: {
        url: 'https://portal.test/help',
        items: [{ title: 'Workstation tools', icon: 'group', links: [{ title: 'Teams', url: 'http://127.0.0.1:8765/' }] }],
      } },
      backend: { baseUrl }, permission: { enabled: true },
      openchoreo: { features: { auth: { enabled: true }, authz: { enabled: true }, workflows: { enabled: false } } },
    } })
  }, { baseUrl: origin, navigation })
  await page.route('**/*', async route => {
    const request = route.request()
    const url = new URL(request.url())
    if (url.origin !== origin) return route.abort()
    const path = url.pathname
    if (!path.startsWith('/api/')) {
      const resource = join(dist, request.isNavigationRequest() ? 'index.html' : path)
      if (relative(dist, resource).startsWith('..') || !existsSync(resource)) return route.abort()
      return route.fulfill({ path: resource })
    }
    const respond = (json: unknown, status = 200) => route.fulfill({ json, status })
    if (path === '/api/auth/openchoreo-auth/refresh') return state.session ? respond(loggedIn) : respond({}, 401)
    if (!state.session) return respond({}, 401)
    if (path.endsWith('/.backstage/auth/v1/cookie')) return respond({ expiresAt: new Date(Date.now() + 3600000).toISOString() })
    if (path === '/api/permission/authorize') {
      const items = request.postDataJSON().items as { id: string }[]
      return respond({ items: items.map(({ id }) => ({ id, result: 'ALLOW' })) })
    }
    if (path === '/api/permission/evaluate-with-context') return respond({ allowed: true })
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
      const kind = url.searchParams.get('filter')?.split('=')[1]?.toLowerCase()
      const items = all.filter(item => !kind || item.entity.kind.toLowerCase() === kind).map(item => item.entity)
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
    if (path === '/api/catalog/entities' || path === '/api/openchoreo/deploy') return respond([])
    const selected = url.searchParams.get('namespaceName') === partner.namespace ? partner : scope
    if (path === '/api/openchoreo/platform-resource/definition') return respond({ success: true, data: exampleComponent(selected) })
    if (path === '/api/openchoreo/release-bindings') return respond({ success: true, data: { items: [flatBinding(selected)] } })
    if (path === '/api/openchoreo/component-release') return respond({ success: true,
      data: boundRelease(selected, url.searchParams.get('releaseName')!) })
    if (path === '/api/openchoreo/resourcetree') return respond(boundTree(selected, url.searchParams.get('releaseBindingName')!))
    if (path === '/api/openchoreo/resource-events') return respond({ events: [] })
    if (path === '/api/openchoreo/component' || path === '/api/openchoreo/project') return respond({ uid: 'fixture-id' })
    return respond({}, 404)
  })
  return state
}
