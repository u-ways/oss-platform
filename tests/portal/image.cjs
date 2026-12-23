// Run on stdin in the image. Exercise the real catalogue, SQLite, full sync,
// permission condition translation and authenticated Backstage service client.
// Only OpenChoreo responses, team membership and the caller's grants are fixtures.
const assert = require('node:assert/strict')
const { createBackend } = require('@backstage/backend-defaults')
const { coreServices, createBackendPlugin, createServiceFactory } = require('@backstage/backend-plugin-api')
const { catalogServiceRef } = require('@backstage/plugin-catalog-node')
const { ConfigReader } = require('@backstage/config')
const { openChoreoTokenServiceRef } = require('@openchoreo/openchoreo-auth')
const openchoreo = require('@openchoreo/backstage-plugin-catalog-backend-module')
const { OpenChoreoPermissionPolicy } = require('@openchoreo/backstage-plugin-permission-backend-module-openchoreo-policy')

const baseUrl = 'http://127.0.0.1:7007'
const teams = ['team-platform', 'team-payments'].map(name => ({
  apiVersion: 'backstage.io/v1alpha1', kind: 'Group', metadata: { name }, spec: { type: 'team', children: [] },
}))
require('node:fs').writeFileSync('/tmp/org.yaml', teams.map(group => JSON.stringify(group)).join('\n---\n'))
serveRegistrations(registrations)
const backend = createBackend()
const add = (service, factory) => backend.add(createServiceFactory({ service, deps: {}, factory }))
add(coreServices.rootConfig, () => new ConfigReader({
  app: { baseUrl, title: 'Receipt test' },
  backend: { baseUrl, listen: { host: '127.0.0.1', port: 7007 }, database: { client: 'better-sqlite3', connection: { directory: '/tmp' } } },
  openchoreo: { baseUrl: 'https://openchoreo.invalid', events: { enabled: false }, schedule: { frequency: 3, timeout: 10 } },
  catalog: { locations: [{ type: 'file', target: '/tmp/org.yaml', rules: [{ allow: ['Group'] }] }], processingInterval: { seconds: 1 } },
}))
add(openChoreoTokenServiceRef, () => ({ hasServiceCredentials: () => false }))
backend.add(require('@backstage/plugin-catalog-backend').default)
backend.add(openchoreo.annotationStoreFactory)
backend.add(openchoreo.default)

let allowed = true
const policy = new OpenChoreoPermissionPolicy({
  logger: { debug() {}, info() {}, warn() {}, error: console.error },
  authzService: { getCapabilitiesForUser: async () => ({ capabilities: {
    'component:view': { allowed: [{ path: 'ns/team-payments' }],
      denied: allowed ? [] : [{ path: 'ns/team-payments/project/payments/component/receipt-publisher' }] },
  } }) },
})
add(coreServices.permissions, () => ({
  authorizeConditional(requests, { credentials }) {
    const reader = credentials.principal.subject === 'plugin:probe' ? { info: { userEntityRef: 'user:default/reader' } } : undefined
    return Promise.all(requests.map(request => policy.handle(request, reader)))
  },
}))

let check, withdrawn, checkTryOut
backend.add(createBackendPlugin({
  pluginId: 'probe',
  register(env) {
    env.registerInit({
      deps: { catalog: catalogServiceRef, auth: coreServices.auth },
      async init({ catalog, auth }) {
        const options = { credentials: await auth.getOwnServiceCredentials() }
        const read = ref => catalog.getEntityByRef(ref, options)
        checkTryOut = async () => {
          // A plugin that could read the catalogue is still not an end user.
          const issued = await auth.getPluginRequestToken({ onBehalfOf: options.credentials, targetPluginId: 'catalog' })
          const result = await originalFetch(baseUrl + '/api/catalog/osp/receipts/try', {
            method: 'POST',
            headers: {
              Origin: baseUrl, 'Content-Type': 'application/json', 'X-OSP-Receipt-Digest': digest,
              Authorization: 'Bearer ' + issued.token,
            },
            body: JSON.stringify({ requestId: 'receipt-0000000000000000', paymentId: 'payment-0000000000000000' }),
          })
          assert.equal(result.status, 401)
          await result.body?.cancel()
        }
        check = async visible => {
          const api = await read('api:team-payments/payment-receipts')
          const result = await catalog.queryEntities({ filter: { kind: 'api' } }, options)
          assert.equal(api?.metadata.name, visible ? 'payment-receipts' : undefined)
          assert.deepEqual(result.items.map(item => item.metadata.name), visible ? ['payment-receipts'] : [])
        }
        withdrawn = async () => {
          const worker = await read('component:team-payments/receipt-worker')
          return worker && !worker.relations.some(edge => ['consumesApi', 'dependsOn'].includes(edge.type)) &&
            !await read('api:team-payments/payment-receipts')
        }
      },
    })
  },
}))

async function main() {
  await backend.start()
  while (!readReceiptCatalogue().digest) await new Promise(resolve => setTimeout(resolve, 500))
  assert.deepEqual(readReceiptCatalogue(), { collision: false, digest })
  await check(true)
  await checkTryOut()
  allowed = false
  await check(false)
  allowed = true
  // Withdraw only the sender. Check removal of the API's edges on a
  // surviving Component through the actual catalogue stitching engine.
  serveRegistrations(registrations.filter(row => !row.metadata.name.startsWith('receipt-publisher')))
  while (!await withdrawn()) await new Promise(resolve => setTimeout(resolve, 500))
  assert.deepEqual(readReceiptCatalogue(), { collision: false, digest: false })
  await check(false)
  await backend.stop()
  console.log('PASS packaged Backstage catalogue, SQLite verification, restricted reads and withdrawal')
}

setTimeout(() => { console.error('Timed out verifying the packaged catalogue'); process.exit(1) }, 60000)
main().then(() => process.exit(0)).catch(error => { console.error(error); process.exit(1) })
