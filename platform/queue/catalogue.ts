// Compiled inside OpenChoreo's catalogue module. Only the reviewed, local definition
// is admitted. No URL, source code or message is read from a Component annotation.
import type { AuthService } from '@backstage/backend-plugin-api'
import { parseEntityRef, stringifyEntityRef, type Entity } from '@backstage/catalog-model'
import { processingResult, type CatalogProcessor, type CatalogService } from '@backstage/plugin-catalog-node'
import type { OpenChoreoComponents } from '@openchoreo/openchoreo-client-node'
import { definition } from './receiptDefinition'

// The catalogue index reads metadata, not the embedded AsyncAPI document.
const { title, description } = JSON.parse(definition).info
const marker = 'oss-platform.dev/contract'
const name = 'payment-receipts'
const api = 'api:team-payments/payment-receipts'
const publisher = 'component:team-payments/receipt-publisher'
const worker = 'component:team-payments/receipt-worker'
const broker = 'component:team-platform/receipt-queue'
const location = 'provider:OpenChoreoEntityProvider'
const targets = [publisher, worker, broker]
const managed = 'app.kubernetes.io/managed-by'
type Component = OpenChoreoComponents['schemas']['Component']
type Workload = OpenChoreoComponents['schemas']['Workload']

export function ours(entity: Entity) {
  return stringifyEntityRef(entity) === api && entity.metadata.labels?.[marker] === name &&
    entity.metadata.annotations?.['backstage.io/managed-by-location'] === location &&
    entity.spec?.owner === 'group:default/team-payments' && entity.spec.system === 'payments' &&
    entity.spec.type === 'asyncapi'
}

// Observe before the stock importer's map can collapse duplicate names. Never take
// ownership of a Component. Withdrawal is just a full import without our API.
export class ReceiptRegistration {
  private readonly seen = new Map<string, boolean>()

  observe(namespace: string, project: string, component: Component, workloads: Workload[]) {
    const ref = `component:${namespace}/${component.metadata.name}`
    if (!targets.includes(ref)) return
    const workload = workloads[0]
    const endpoints = workload?.spec?.endpoints ?? {}
    this.seen.set(ref, !this.seen.has(ref) && namespace === `team-${project}` &&
      component.metadata.namespace === namespace && !component.metadata.deletionTimestamp &&
      component.metadata.labels?.[managed] === 'oss-platform-queue' &&
      component.metadata.annotations?.[marker] === name &&
      component.metadata.annotations['backstage.io/owner'] === `group:default/${namespace}` &&
      component.spec?.owner.projectName === project && !component.spec.autoDeploy &&
      component.spec.componentType.name === (ref === broker ? 'deployment/service' : 'deployment/worker') &&
      workloads.length === 1 && workload.metadata.namespace === namespace && !workload.metadata.deletionTimestamp &&
      workload.metadata.labels?.[managed] === 'oss-platform-queue' &&
      workload.metadata.name === `${component.metadata.name}-workload` &&
      workload.spec?.owner?.componentName === component.metadata.name && workload.spec.owner.projectName === project &&
      (ref === broker
        ? Object.keys(endpoints).length === 1 && endpoints.nats?.type === 'TCP' && endpoints.nats.port === 4222 && !endpoints.nats.schema
        : !Object.keys(endpoints).length))
  }

  async append(entities: Entity[], catalog?: CatalogService, auth?: AuthService) {
    if (this.seen.size !== targets.length) return
    for (const ref of targets) {
      const matches = entities.filter(entity => stringifyEntityRef(entity) === ref)
      const { namespace } = parseEntityRef(ref)
      if (!this.seen.get(ref) || matches.length !== 1 ||
          matches[0].spec?.owner !== `group:default/${namespace}` ||
          matches[0].spec?.system !== namespace.slice(5)) throw new Error('invalid receipt registration')
    }
    if (!catalog || !auth) throw new Error('cannot check receipt API ownership')
    const { items: [current, ...existing] } = await catalog.getEntitiesByRefs(
      { entityRefs: [api, ...targets] }, { credentials: await auth.getOwnServiceCredentials() })
    if (existing.some((row, index) => row && (stringifyEntityRef(row) !== targets[index] ||
        row.metadata.annotations?.['backstage.io/managed-by-location'] !== location ||
        row.metadata.labels?.['openchoreo.io/managed'] !== 'true')))
      throw new Error('receipt component reference already in use')
    if ((current && !ours(current)) || entities.some(entity => stringifyEntityRef(entity) === api))
      throw new Error('receipt API reference already in use')

    entities.push({
      apiVersion: 'backstage.io/v1alpha1', kind: 'API',
      metadata: {
        namespace: 'team-payments', name, title, description,
        labels: { [marker]: name },
        annotations: {
          'backstage.io/managed-by-location': location, 'backstage.io/managed-by-origin-location': location,
          'openchoreo.io/namespace': 'team-payments', 'openchoreo.io/project': 'payments',
          'openchoreo.io/component': 'receipt-publisher',
        },
      },
      spec: { owner: 'group:default/team-payments', system: 'payments', type: 'asyncapi', lifecycle: 'experimental', definition },
    })
  }
}

// All edges belong to the API. Backstage removes both directions with it, including
// when events refresh a Component independently of the provider's next full import.
export const receiptRelations: CatalogProcessor = {
  getProcessorName: () => 'PaymentReceiptRelations',
  async postProcessEntity(entity, _location, emit) {
    if (ours(entity)) {
      const pair = (from: string, to: string, type: string, inverse: string) => {
        const source = parseEntityRef(from)
        const target = parseEntityRef(to)
        emit(processingResult.relation({ source, target, type }))
        emit(processingResult.relation({ source: target, target: source, type: inverse }))
      }
      pair(publisher, api, 'providesApi', 'apiProvidedBy')
      pair(worker, api, 'consumesApi', 'apiConsumedBy')
      for (const client of [publisher, worker]) pair(client, broker, 'dependsOn', 'dependencyOf')
    }
    return entity
  },
}
