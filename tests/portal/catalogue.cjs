// Run in the exact, checksum-verified OpenChoreo workspace with its immutable lock.
// Exercise real provider translation, Backstage processing and both policy entry points.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const { transformSync } = require('esbuild')
const { ConfigReader } = require('@backstage/config')
const { stringifyEntityRef: ref } = require('@backstage/catalog-model')
const { catalogEntityReadPermission } = require('@backstage/plugin-catalog-common/alpha')
const { BuiltinKindsEntityProcessor } = require('@backstage/plugin-catalog-backend')
const { Parser } = require('@asyncapi/parser')

// Stock publishes the workspace packages as CommonJS. Resolve sibling workspaces
// from the pinned source in this test only, keeping node_modules out of the overlay.
require.extensions['.ts'] = (mod, file) => {
  mod._compile(transformSync(fs.readFileSync(file), { loader: 'ts', format: 'cjs', target: 'node22' }).code, file)
}
const catalog = 'catalog-backend-module-openchoreo'
const policy = 'permission-backend-module-openchoreo-policy'
const { OpenChoreoEntityProvider } = require(`./overlay/${catalog}.cjs`)
const { receiptRelations } = require(`./plugins/${catalog}/src/catalogue.ts`)
const { OpenChoreoPermissionPolicy, matchesCatalogEntityCapability: rule } = require(`./overlay/${policy}.cjs`)
const registrations = require('./overlay/registrations.json')
const receipt = 'api:team-payments/payment-receipts'
const sender = 'component:team-payments/receipt-publisher'
const receiver = 'component:team-payments/receipt-worker'
const broker = 'component:team-platform/receipt-queue'
const logger = { debug() {}, info() {}, warn() {}, error(message) { errors.push(message) } }
let errors

async function sync(items, existing, previousSender) {
  const requests = serveRegistrations(items)
  errors = []
  let entities
  const provider = new OpenChoreoEntityProvider({ run: ({ fn }) => fn() }, logger,
    new ConfigReader({ openchoreo: { baseUrl: 'https://openchoreo.invalid' } }), undefined, undefined,
    { async getEntitiesByRefs({ entityRefs }) {
      assert.deepEqual(entityRefs, [receipt, sender, receiver, broker])
      return { items: [existing, previousSender, undefined, undefined] }
    } },
    { async getOwnServiceCredentials() { return {} } })
  await provider.connect({ async applyMutation(mutation) {
    assert.equal(mutation.type, 'full')
    entities = mutation.entities.map(row => row.entity)
  } })
  assert.ok(entities && requests.has('workloads'), JSON.stringify(errors))
  const graph = entities.filter(entity => ['API', 'Component'].includes(entity.kind))
  const builtin = new BuiltinKindsEntityProcessor()
  for (const row of graph) {
    assert.ok(await builtin.validateEntityKind(row))
    for (const processor of [builtin, receiptRelations]) {
      await processor.postProcessEntity(row, {}, result => {
        const { source, type, target } = result.relation
        const from = graph.find(item => ref(item) === ref(source))
        if (from) (from.relations ??= []).push({ type, targetRef: ref(target) })
      })
    }
  }
  return graph
}

function matches(query, entity) {
  if (query.not) return !matches(query.not, entity)
  if (query.anyOf) return query.anyOf.some(item => matches(item, entity))
  if (query.allOf) return query.allOf.every(item => matches(item, entity))
  const map = query.key.match(/^metadata\.(annotations|labels)\.(.+)$/)
  const value = map
    ? entity.metadata[map[1]]?.[map[2]]
    : query.key.split('.').reduce((obj, key) => obj?.[key], entity)
  return value !== undefined && (!query.values || query.values.includes(value.toLowerCase()))
}

async function checkAccess(graph, allowed, denied, expected) {
  const paths = list => list.map(path => ({ path }))
  const policy = new OpenChoreoPermissionPolicy({ logger, authzService: {
    getCapabilitiesForUser: async () => ({ capabilities: {
      'component:view': { allowed: paths(allowed), denied: paths(denied) },
    } }),
  } })
  const decision = await policy.handle({ permission: catalogEntityReadPermission }, { info: { userEntityRef: 'user:default/reader' } })
  assert.equal(decision.result, 'CONDITIONAL')
  const params = decision.conditions.params
  const query = rule.toQuery(params)
  const http = { kind: 'API', metadata: { name: 'payment-receipts', namespace: 'team-payments' }, spec: { type: 'openapi' } }
  for (const entity of [...graph, http]) {
    const canRead = entity === http || expected.includes(ref(entity))
    assert.equal(rule.apply(entity, params), canRead, ref(entity))
    assert.equal(matches(query, entity), canRead, ref(entity))
  }
}

async function main() {
  const graph = await sync(registrations)
  assert.deepEqual(errors, [])
  assert.equal(graph.length, 4)
  await testReceiptTryOut(graph)
  function edge(source, type, targetRef) {
    const row = graph.find(entity => ref(entity) === source)
    assert.deepEqual(row.relations.filter(r => r.type === type), [{ type, targetRef }])
  }
  edge(receipt, 'ownedBy', 'group:default/team-payments')
  edge(receipt, 'partOf', 'system:team-payments/payments')
  edge(receipt, 'apiProvidedBy', sender)
  edge(receipt, 'apiConsumedBy', receiver)
  edge(sender, 'providesApi', receipt)
  edge(receiver, 'consumesApi', receipt)
  edge(receiver, 'dependsOn', broker)
  edge(sender, 'dependsOn', broker)
  edge(broker, 'ownedBy', 'group:default/team-platform')
  const api = graph.find(entity => ref(entity) === receipt)
  assert.equal(api.spec.type, 'asyncapi')
  const info = JSON.parse(api.spec.definition).info
  assert.ok(info.description.trim())
  assert.equal(api.metadata.title, info.title)
  assert.equal(api.metadata.description, info.description)
  assert.equal(api.metadata.labels['openchoreo.io/managed'], undefined)
  const { document, diagnostics } = await new Parser().parse(api.spec.definition)
  assert.ok(document && !diagnostics.some(d => d.severity === 0), 'invalid AsyncAPI document')
  const payments = 'ns/team-payments/project/payments'
  await checkAccess(graph, [payments], [], [receipt, sender, receiver])
  await checkAccess(graph, [payments], [payments + '/component/receipt-worker'], [sender, receipt])
  await checkAccess(graph, ['*'], [payments + '/component/receipt-publisher'], [receiver, broker])
  await checkAccess(graph, ['ns/team-platform'], [], [broker])
  const previous = structuredClone(api)
  previous.spec.definition = 'earlier reviewed version'
  delete previous.metadata.description
  assert.deepEqual(await sync(registrations, previous), graph)
  const withdrawn = await sync(registrations.filter(item => item.metadata.name !== 'receipt-publisher'), api)
  assert.ok(!withdrawn.some(entity => ref(entity) === receipt || entity.relations.some(r => r.targetRef === receipt)))
  const wrong = structuredClone(registrations)
  const senderRow = wrong.find(row => row.metadata.name === 'receipt-publisher')
  senderRow.metadata.annotations['backstage.io/owner'] = 'group:default/team-platform'
  const foreign = { kind: 'Component', metadata: { name: 'receipt-publisher', namespace: 'team-payments' } }
  const noListener = structuredClone(registrations)
  delete noListener.find(row => row.metadata.name === 'receipt-queue-workload').spec.endpoints
  const conflicts = [
    [wrong], [noListener], [[...registrations, senderRow]], [registrations, { ...api, metadata: { ...api.metadata, labels: {} } }],
    [registrations, undefined, foreign],
  ]
  for (const input of conflicts) {
    const refused = await sync(...input)
    assert.ok(!refused.some(entity => ref(entity) === receipt))
    assert.match(errors.join(' '), /Cannot publish Payment receipts/)
  }
  fs.writeFileSync('receipts.json', JSON.stringify(graph))
  console.log('PASS pinned receipt catalogue, AsyncAPI parser, owner, relations, lifecycle and caller permissions')
}

main().catch(error => { console.error(error); process.exitCode = 1 })
