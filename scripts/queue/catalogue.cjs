// Executed inside the pinned Backstage container. Do not return definitions,
// user data, arbitrary annotations or catalogue rows to the operator.
function readReceiptCatalogue() {
  const db = require('better-sqlite3')(process.env.SQLITE_STORAGE_DIR + '/catalog.sqlite',
    { readonly: true, fileMustExist: true })
  const find = db.prepare('SELECT final_entity FROM final_entities WHERE entity_ref = ?')
  const read = ref => JSON.parse(find.get(ref)?.final_entity ?? 'null')
  const api = 'api:team-payments/payment-receipts'
  const publisher = 'component:team-payments/receipt-publisher'
  const worker = 'component:team-payments/receipt-worker'
  const broker = 'component:team-platform/receipt-queue'
  const payments = 'group:default/team-payments'
  const platform = 'group:default/team-platform'
  const entity = read(api)
  const location = 'provider:OpenChoreoEntityProvider'
  const foreign = [publisher, worker, broker].map(read).some(row => row &&
    (row.metadata.annotations?.['backstage.io/managed-by-location'] !== location || row.metadata.labels?.['openchoreo.io/managed'] !== 'true'))
  const collision = foreign || (!!entity && (entity.metadata.labels?.['oss-platform.dev/contract'] !== 'payment-receipts' ||
    entity.metadata.annotations?.['backstage.io/managed-by-location'] !== location ||
    entity.spec?.owner !== payments || entity.spec?.system !== 'payments' || entity.spec?.type !== 'asyncapi'))
  function active(row) {
    const tags = row?.metadata.annotations
    return !!row && tags?.['backstage.io/orphan'] !== 'true' && !tags?.['openchoreo.io/deletion-timestamp']
  }
  function linked(source, type, ...targets) {
    const row = read(source)
    return active(row) && row.relations?.filter(rel => rel.type === type).map(rel => rel.targetRef).sort().join() === targets.sort().join()
  }
  const ready = !collision && active(read(payments)) && active(read(platform)) &&
    linked(api, 'ownedBy', payments) && linked(api, 'partOf', 'system:team-payments/payments') &&
    linked(api, 'apiProvidedBy', publisher) && linked(api, 'apiConsumedBy', worker) &&
    linked(publisher, 'providesApi', api) && linked(worker, 'consumesApi', api) && linked(broker, 'ownedBy', platform) &&
    linked(broker, 'dependencyOf', publisher, worker) &&
    [publisher, worker].every(client => linked(client, 'ownedBy', payments) && linked(client, 'dependsOn', broker))
  db.close()
  const digest = ready && require('node:crypto').createHash('sha256').update(entity.spec.definition).digest('hex')
  return { collision, digest }
}
