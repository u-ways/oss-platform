import type { Kind } from '../../platform/portal/catalogue'
import { exampleEntities, rawList, scope } from './example'

export const publisher = { ...scope, component: 'receipt-publisher', environment: 'development' }
export const worker = { ...publisher, component: 'receipt-worker' }
export const broker = { ...publisher, namespace: 'team-platform', project: 'platform', component: 'receipt-queue' }
export const receiptPath = '/catalog/team-payments/api/payment-receipts'
export const clients = [publisher, worker, broker]
const slug = 'u-ways/oss-platform'
export const receiptRepository = 'https://github.com/' + slug
export const receiptFile = receiptRepository + '/blob/main/examples/payments-receipts/receipt.py'

export function selectedClient(query: URLSearchParams) {
  const name = query.get('resourceName') ?? query.get('componentName')
  return clients.find(item => item.component === name && item.namespace === query.get('namespaceName'))
}

export function receiptComponent({ namespace, project, component }: typeof scope) {
  return {
    metadata: { namespace, name: component, annotations: {
      'backstage.io/owner': `group:default/${namespace}`,
      ...(component !== broker.component && {
        'github.com/project-slug': slug, 'backstage.io/source-location': 'url:' + receiptFile,
      }),
    } },
    spec: { autoDeploy: false, owner: { projectName: project },
      componentType: { name: component === broker.component ? 'deployment/service' : 'deployment/worker' } },
  }
}

export function receiptWorkload({ namespace, project, component }: typeof scope) {
  return {
    metadata: { namespace, name: `${component}-workload` },
    spec: {
      owner: { projectName: project, componentName: component },
      ...(component === broker.component && { endpoints: { nats: { type: 'TCP', port: 4222 } } }),
    },
  }
}

// Minimal relations for the offline suite. The compiled suite uses actual
// processor output from the pinned backend instead.
export function receiptRows(kind: Kind, definition: string, omit?: string): unknown[] {
  const apiRef = 'api:team-payments/payment-receipts'
  const ref = (item: typeof scope) => `component:${item.namespace}/${item.component}`
  const { api } = exampleEntities(publisher)
  if (kind === 'api') return [{
    ...api,
    metadata: {
      namespace: publisher.namespace, name: 'payment-receipts', title: 'Payment receipts',
      labels: { 'oss-platform.dev/contract': 'payment-receipts' },
      annotations: {
        ...exampleEntities(publisher).component.metadata.annotations,
        'backstage.io/managed-by-location': 'provider:OpenChoreoEntityProvider',
      },
    },
    spec: { ...api.spec, type: 'asyncapi', lifecycle: 'experimental', definition },
    relations: [...api.relations, { type: 'apiConsumedBy', targetRef: ref(worker) }],
  }]
  if (kind !== 'component') return rawList(kind, broker)
  return clients.filter(item => item.component !== omit).map(item => {
    const { component } = exampleEntities(item)
    if (item !== broker) Object.assign(component.metadata.annotations, {
      'github.com/project-slug': omit === 'matching-repository' && item === worker ? 'other/oss-platform' : slug,
    })
    const relations = [component.relations[0]]
    if (item !== broker) {
      relations.push({ type: item === publisher ? 'providesApi' : 'consumesApi', targetRef: apiRef })
      relations.push({ type: 'dependsOn', targetRef: ref(broker) })
    } else for (const client of [publisher, worker]) relations.push({ type: 'dependencyOf', targetRef: ref(client) })
    const type = receiptComponent(item).spec.componentType.name
    return { ...component, spec: { type, owner: component.spec.owner, system: item.project }, relations }
  })
}
