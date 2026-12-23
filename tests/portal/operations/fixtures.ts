import type {
  PortalContext, PortalHost, PortalResult, PortalSource,
} from '../../../platform/portal/contract'

// Entirely synthetic. The example scope is shared with the portal journeys.
export const scope: PortalContext = {
  namespace: 'team-payments', project: 'payments',
  component: 'osp-smoke-api', environment: 'production',
}
export const observedAt = '2026-12-10T13:12:00Z'
export const marker = 'PRIVATE_FIXTURE_VALUE'
export const owner = { projectName: scope.project, componentName: scope.component }
export const component = {
  kind: 'Component', metadata: { namespace: scope.namespace, name: scope.component },
  spec: {
    owner: { projectName: scope.project },
    componentType: { name: 'deployment/rollout-service' },
  },
}
export const releaseName = 'osp-smoke-api-test-release'

export function binding(environment = scope.environment) {
  return {
    kind: 'ReleaseBinding',
    metadata: { name: scope.component + '-' + environment, namespace: scope.namespace, generation: 7 },
    spec: { owner, environment, releaseName, workloadOverrides: { env: [{ value: marker }] } },
    status: {
      observedGeneration: 7, lastSpecUpdateTime: '2026-12-10T13:00:00Z',
      conditions: [{
        type: 'Ready', status: 'False', reason: 'Progressing', observedGeneration: 7,
        lastTransitionTime: '2026-12-10T13:02:00Z', message: marker,
      }],
    },
  }
}

export const runtime = 'dp-test-payments'
export function ref(kind: string, name: string) {
  return { kind, name, namespace: runtime, uid: kind.toLowerCase() + '-' + name }
}

export function node(kind: string, name: string, object: object = {}, parents: object[] = []) {
  return { ...ref(kind, name), parentRefs: parents, object }
}

export const pod = node('Pod', 'api-pod', {
  spec: { containers: [{ env: [{ value: marker }] }] },
  status: {
    containerStatuses: [{ state: { waiting: { reason: 'ImagePullBackOff', message: marker } } }],
  },
})
export function tree(nodes: object[], environment = scope.environment) {
  const bindingName = binding(environment).metadata.name
  return { bindingName, releaseName, renderedReleases: [{ name: bindingName, targetPlane: 'dataplane', nodes }] }
}

export function ready(data: unknown): PortalResult {
  return { state: 'ready', data, observedAt }
}

export type Responses = Partial<Record<PortalSource, PortalResult>>

export function responses(overrides: Responses = {}, environment = scope.environment): Responses {
  return {
    component: ready(component), binding: ready(binding(environment)),
    tree: ready(tree([pod], environment)), events: ready([]),
    ...overrides,
  }
}

export function reader(results: Responses) {
  const calls: { source: PortalSource, scope: PortalContext, signal: AbortSignal }[] = []
  const host: PortalHost = {
    async read(source, context, signal) {
      calls.push({ source, scope: context, signal })
      return results[source] ?? { state: 'unavailable' }
    },
    href: () => undefined,
  }
  return { host, calls }
}

export const development = { ...scope, environment: 'development' }
export const deploy = ref('Deployment', 'api')
export const set = ref('ReplicaSet', 'api-current')

export function revision(number: number) {
  return { annotations: { 'deployment.kubernetes.io/revision': String(number) } }
}

export function failingPod(name: string, reason = 'ImagePullBackOff', parent = set) {
  return node('Pod', name, {
    status: { containerStatuses: [{ state: { waiting: { reason, message: marker } } }] },
  }, [parent])
}

export function developmentTree(pods: object[]) {
  return tree([
    node('Deployment', deploy.name, { metadata: revision(2), spec: { replicas: 1 }, status: { readyReplicas: 1 } }),
    node('ReplicaSet', set.name, { metadata: revision(2) }, [deploy]),
    ...pods,
  ], development.environment)
}

export function eventFor(podName: string, reason: string, minute = '04', count = 1) {
  return {
    ...ref('Pod', podName),
    events: [{ reason, type: 'Warning', count, message: marker, lastTimestamp: '2026-12-10T13:' + minute + ':00Z' }],
  }
}
