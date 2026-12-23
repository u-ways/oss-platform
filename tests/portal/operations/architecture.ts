import { component, marker, node, owner, scope, tree } from './fixtures'
import { parked, rolloutNode } from './production'

export const owned = {
  ...component,
  metadata: { ...component.metadata, annotations: { 'backstage.io/owner': 'group:default/team-payments' } },
}

export const workload = {
  kind: 'Workload',
  metadata: { name: 'payments-workload', namespace: scope.namespace },
  spec: {
    owner,
    endpoints: { http: { type: 'HTTP', port: 8080, schema: { content: marker } } },
    dependencies: {
      endpoints: [{ project: 'invoices', component: 'receipts', name: 'api', envBindings: { host: marker } }],
      resources: [{ ref: 'ledger', fileBindings: { path: marker } }],
    },
  },
}
export const routeLabels = { 'openchoreo.dev/endpoint-name': 'http' }

export function route(refs: object[]) {
  return node('HTTPRoute', 'api-http', {
    metadata: { labels: routeLabels },
    spec: { rules: [{ matches: [{ path: { value: '/metrics' } }] }, { backendRefs: refs }] },
  })
}

export const service = node('Service', scope.component, { spec: { ports: [{ port: 8080 }] } })

export function architectureTree() {
  return tree([
    parked, rolloutNode(), service,
    route([{ name: scope.component, port: 8080 }]),
    node('Service', 'unrelated', { metadata: { labels: routeLabels } }),
  ])
}
