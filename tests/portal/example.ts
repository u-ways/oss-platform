import type { PortalContext } from '../../platform/portal/contract'
import { entry, kinds, type Directory, type Kind } from '../../platform/portal/catalogue'

export const scope: PortalContext = {
  namespace: 'team-payments', project: 'payments', component: 'osp-smoke-api', environment: 'staging',
}
export const partner: PortalContext = { ...scope, namespace: 'team-delivery', project: 'delivery' }
export const observedAt = '2026-03-20T08:40:00Z'

export function exampleEntities(current = scope) {
  const { project, component, namespace } = current
  const owner = `group:default/${namespace}`
  const api = `${project}-${component}-http`
  const managed = { 'openchoreo.io/managed': 'true' }
  const annotations = { 'openchoreo.io/namespace': namespace, 'openchoreo.io/project': project, 'openchoreo.io/component': component }
  const owned = { type: 'ownedBy', targetRef: owner }
  return {
    group: { kind: 'Group', metadata: { namespace: 'default', name: namespace }, spec: { type: 'team', children: [] } },
    system: {
      kind: 'System', metadata: { namespace, name: project, labels: managed, description: `Services for ${project}.`,
        title: project[0].toUpperCase() + project.slice(1), annotations: { 'openchoreo.io/project-id': project } },
      relations: [owned], spec: { owner },
    },
    component: {
      kind: 'Component', metadata: { namespace, name: component, labels: managed, annotations },
      spec: { type: 'service', system: project, owner, providesApis: [api] },
      relations: [owned, { type: 'providesApi', targetRef: `api:${namespace}/${api}` }],
    },
    api: {
      kind: 'API', metadata: { namespace, name: api, title: `${component} HTTP API`, labels: managed,
        annotations: { ...annotations, 'openchoreo.io/endpoint-name': 'http' } },
      spec: { system: project, type: 'openapi', owner },
      relations: [owned, { type: 'apiProvidedBy', targetRef: `component:${namespace}/${component}` }],
    },
    environment: ['development', 'staging', 'production'].map(name => ({
      kind: 'Environment', metadata: { namespace, name, labels: managed },
    })),
  }
}

export function rawList(kind: Kind, current = scope): unknown[] {
  const item = exampleEntities(current)[kind]
  return Array.isArray(item) ? item : [item]
}

export function directory(...scopes: PortalContext[]) {
  return Object.fromEntries(kinds.map(kind => [kind, {
    state: 'ready', observedAt,
    data: scopes.flatMap(current => rawList(kind, current).map(raw => entry(raw, kind)!)),
  }])) as Directory
}

export function exampleComponent(current = scope) {
  return {
    metadata: { namespace: current.namespace, name: current.component, annotations: {
      'backstage.io/owner': `group:default/${current.namespace}`,
      'github.com/project-slug': `sample/${current.component}`,
    } },
    spec: { owner: { projectName: current.project }, componentType: { name: 'deployment/rollout-service' } },
  }
}

export function flatBinding(current = scope) {
  return {
    namespaceName: current.namespace, projectName: current.project, componentName: current.component,
    environment: current.environment, name: `web-${current.environment}`, releaseName: `snapshot-${current.environment}`,
    status: 'Ready', conditions: [{ type: 'Ready', status: 'True', lastTransitionTime: observedAt }],
    lastSpecUpdateTime: observedAt,
  }
}

export function resource(kind: string, name: string, data: object = {}) {
  const identity = { namespace: 'cell', name, uid: `uid-${kind.toLowerCase()}-${name}` }
  return {
    ...identity, kind, group: kind === 'Pod' ? '' : 'apps', version: 'v1',
    object: { kind, metadata: identity, ...data },
  }
}

export function boundRelease(current: PortalContext, releaseName: string) {
  return {
    metadata: { name: releaseName, namespace: current.namespace },
    spec: {
      owner: { projectName: current.project, componentName: current.component },
      workload: {
        container: { image: 'example.invalid/test/service:staging' },
        source: { repository: 'https://github.com/sample/osp-smoke-api', commit: 'a'.repeat(40), authoredAt: observedAt },
        endpoints: { http: { type: 'HTTP', port: 8080, visibility: ['external'] } },
      },
    },
  }
}

export function boundTree(current: PortalContext, bindingName: string) {
  const deployment = resource('Deployment', current.component)
  const replicaSet = resource('ReplicaSet', 'api-current')
  const pod = resource('Pod', 'api-candidate')
  const labels = {
    'openchoreo.dev/namespace': current.namespace, 'openchoreo.dev/component': current.component,
    'openchoreo.dev/project': current.project, 'openchoreo.dev/environment': current.environment,
  }
  const annotations = { 'deployment.kubernetes.io/revision': '7' }
  const controller = (node: typeof deployment, parent?: typeof deployment) => ({
    ...node, parentRefs: parent ? [{ ...parent.object.metadata, kind: parent.kind }] : [],
    object: {
      ...node.object, metadata: { ...node.object.metadata, labels, annotations, generation: 1 },
      spec: { replicas: 1 }, status: { observedGeneration: 1, replicas: 1, readyReplicas: 0 },
    },
  })
  const candidate = {
    ...pod, createdAt: observedAt, object: {
      ...pod.object, metadata: { ...pod.object.metadata, labels, ownerReferences: [{
        kind: replicaSet.kind, name: replicaSet.name, uid: replicaSet.uid, controller: true,
      }] },
      status: {
        phase: 'Pending', conditions: [{ type: 'Ready', status: 'False' }],
        containerStatuses: [{ name: 'app', ready: false, state: { waiting: { reason: 'ImagePullBackOff' } } }],
      },
    },
  }
  return { renderedReleases: [{ name: bindingName, targetPlane: 'dataplane',
    nodes: [controller(deployment), controller(replicaSet, deployment), candidate] }] }
}
