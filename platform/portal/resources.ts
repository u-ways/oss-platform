import { array, fields, identifier, ReadError, timestamp, type Fields, type Read } from './access'
import { appsGateway } from './gateway'
import { condition, type Binding } from './bindings'
import type { PortalContext } from './contract'

const kinds = ['Deployment', 'ReplicaSet', 'Pod', 'Service', 'HTTPRoute', 'Rollout', 'AnalysisRun']

function token(value: unknown): value is string {
  return typeof value === 'string' && /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,252}$/.test(value)
}

// Project only named scalar fields. Never forward an object from the tree, even
// for familiar resources such as Pods (which can include literal credentials).
function pick(value: unknown, ...keys: string[]) {
  const result: Fields = {}
  const input = fields(value)
  for (const key of keys) {
    const item = input[key]
    if (token(item) || typeof item === 'boolean' || typeof item === 'number' && Number.isFinite(item)) result[key] = item
  }
  return result
}

// kgateway reports a match index, so "(0)" alone does not identify the
// replaced rule. Require the rollout-service layout with exactly one
// actionless match. Keep the controller message out of the projection.
function replacedMetricsOnly(parent: Fields, spec: Fields) {
  const rules = array(spec.rules).map(fields)
  if (parent.controllerName !== 'kgateway.dev/kgateway' || rules.length !== 2 ||
      array(spec.parentRefs).length !== 1 || array(spec.hostnames).length !== 1) return false
  const rejected = array(parent.conditions).map(fields).filter(item => item.type === 'Accepted')
  if (rejected.length !== 1 || rejected[0].status !== 'False' || rejected[0].reason !== 'RouteRuleReplaced' ||
      rejected[0].message !== 'Replaced Rule (0): no action specified') return false
  const [blocked, serving] = rules
  const paths = rules.map(rule => {
    const matches = array(rule.matches).map(fields)
    if (matches.length !== 1 || Object.keys(matches[0]).length !== 1) return undefined
    const { type, value } = fields(matches[0].path)
    return type === 'PathPrefix' && typeof value === 'string' ? value : undefined
  })
  const filters = array(serving.filters).map(fields)
  const rewrite = fields(filters[0]?.urlRewrite)
  const backend = fields(array(serving.backendRefs)[0])
  return Object.keys(blocked).length === 1 && paths[1] !== undefined && paths[0] === `${paths[1]}/metrics` &&
    array(serving.backendRefs).length === 1 && typeof backend.port === 'number' &&
    Number.isInteger(backend.port) && backend.port > 0 && backend.port <= 65535 &&
    filters[0]?.type === 'URLRewrite' && rewrite.hostname === undefined && fields(rewrite.path).type === 'ReplacePrefixMatch' &&
    fields(rewrite.path).replacePrefixMatch === '/' &&
    (filters.length === 1 || filters.length === 2 && filters[1].type === 'CORS')
}

function details(kind: string, spec: Fields, status: Fields) {
  const desired = pick(spec, 'replicas', 'paused')
  const observed = pick(status, 'phase', 'replicas', 'readyReplicas', 'availableReplicas', 'observedGeneration')
  observed.conditions = array(status.conditions).map(condition)
  if (kind === 'Pod') {
    for (const key of ['containerStatuses', 'initContainerStatuses']) {
      observed[key] = array(status[key]).map(item => {
        const state = fields(fields(item).state)
        return {
          ...pick(item, 'name', 'ready', 'restartCount'),
          state: {
            ...(state.waiting ? { waiting: pick(state.waiting, 'reason') } : {}),
            ...(state.terminated ? { terminated: pick(state.terminated, 'reason', 'exitCode') } : {}),
          },
        }
      })
    }
  }
  if (kind === 'Rollout') {
    const ref = fields(spec.workloadRef)
    if (ref.apiVersion === 'apps/v1') desired.workloadRef = { apiVersion: ref.apiVersion, ...pick(ref, 'kind', 'name') }
    const steps = array(fields(fields(spec.strategy).canary).steps).map(step => ({
      ...pick(step, 'setWeight'),
      ...(fields(step).pause ? { pause: pick(fields(step).pause, 'duration') } : {}),
    }))
    desired.strategy = { canary: { steps } }
    Object.assign(observed, pick(status, 'currentStepIndex', 'stableRS', 'currentPodHash', 'updatedReplicas',
      'abort', 'workloadObservedGeneration'), {
      abortedAt: timestamp(status.abortedAt),
      pauseConditions: array(status.pauseConditions).map(item => ({ ...pick(item, 'reason'), startTime: timestamp(fields(item).startTime) })),
      canary: { currentBackgroundAnalysisRunStatus: pick(fields(status.canary).currentBackgroundAnalysisRunStatus, 'name', 'status') },
    })
  }
  if (kind === 'AnalysisRun') {
    observed.metricResults = array(status.metricResults).map(metric => ({
      ...pick(metric, 'name', 'phase', 'count', 'successful', 'failed', 'error', 'dryRun'),
      measurements: array(fields(metric).measurements).slice(-10).map(item => {
        const { startedAt, finishedAt, value } = fields(item)
        const numeric = typeof value === 'number' ||
          typeof value === 'string' && /^\[?-?\d{1,12}(?:\.\d{1,18})?\]?$/.test(value)
        return { ...pick(item, 'phase'), startedAt: timestamp(startedAt), finishedAt: timestamp(finishedAt),
          value: numeric ? value : undefined }
      }),
    }))
  }
  if (kind === 'Service') desired.ports = array(spec.ports).map(port => pick(port, 'port', 'name', 'protocol', 'targetPort'))
  if (kind === 'HTTPRoute') {
    const gateway = (raw: unknown) => {
      const { name, namespace, kind, group, sectionName, port } = fields(raw)
      if (name !== 'gateway-default' || namespace !== 'openchoreo-data-plane' ||
          kind !== undefined && kind !== 'Gateway' || group !== undefined && group !== 'gateway.networking.k8s.io' ||
          sectionName !== undefined && sectionName !== 'http' || port !== undefined && port !== appsGateway.port) return []
      return [{ name, namespace, kind: 'Gateway', group: 'gateway.networking.k8s.io', sectionName, port }]
    }
    desired.parentRefs = array(spec.parentRefs).flatMap(gateway)
    observed.parents = array(status.parents).map(parent => ({
      parentRef: gateway(fields(parent).parentRef)[0],
      conditions: array(fields(parent).conditions).map(condition),
      replacedMetricsOnly: replacedMetricsOnly(fields(parent), spec),
    }))
    desired.hostnames = array(spec.hostnames).filter(token)
    desired.rules = array(spec.rules).map(rule => ({
      backendRefs: array(fields(rule).backendRefs).map(backend => {
        const { group } = fields(backend)
        if (group !== undefined && group !== '' && !token(group)) throw new ReadError()
        return pick(backend, 'group', 'kind', 'namespace', 'name', 'port', 'weight')
      }),
      matches: array(fields(rule).matches).map(match => {
        const { type, value } = fields(fields(match).path)
        return { path: { type: token(type) ? type : undefined, value: typeof value === 'string' && /^\/[a-zA-Z0-9/-]{0,254}$/.test(value) ? value : undefined } }
      }),
    }))
  }
  return { spec: desired, status: observed }
}

function projectNode(input: unknown, scope: PortalContext) {
  const { name, namespace, kind, group = '', version, uid, object, parentRefs, createdAt } = fields(input)
  if (!token(kind) || !kinds.includes(kind) || !identifier(namespace) || !token(name) ||
      !token(version) || !token(uid) || (group !== '' && !token(group))) return []
  const resource = fields(object)
  const metadata = fields(resource.metadata)
  if (metadata.name !== name || metadata.namespace !== namespace || metadata.uid !== uid ||
      (resource.kind && resource.kind !== kind)) return []
  const labels = fields(metadata.labels)
  for (const key of ['namespace', 'project', 'component', 'environment'] as const) {
    const label = labels[`openchoreo.dev/${key}`]
    if (label !== undefined && label !== scope[key]) return []
  }
  const parent = (ref: unknown) => pick(ref, 'name', 'namespace', 'kind', 'version', 'group', 'uid', 'controller')
  return [{
    name, namespace, kind, group, version, uid, createdAt: timestamp(createdAt),
    parentRefs: parentRefs === undefined ? undefined : array(parentRefs).map(parent),
    object: {
      kind, metadata: {
        name, namespace, uid, generation: pick(metadata, 'generation').generation,
        deletionTimestamp: timestamp(metadata.deletionTimestamp),
        creationTimestamp: timestamp(metadata.creationTimestamp),
        ownerReferences: array(metadata.ownerReferences).map(parent),
        annotations: pick(metadata.annotations, 'deployment.kubernetes.io/revision'),
        labels: pick(labels, 'openchoreo.dev/namespace', 'openchoreo.dev/project', 'openchoreo.dev/component',
          'openchoreo.dev/environment', 'openchoreo.dev/endpoint-name', 'openchoreo.dev/endpoint-visibility',
          'rollouts-pod-template-hash', 'pod-template-hash'),
      },
      ...details(kind, fields(resource.spec), fields(resource.status)),
    },
  }]
}

export async function resourceTree(read: Read, scope: PortalContext, binding: Binding, signal: AbortSignal) {
  const result = fields(await read('resourcetree', { namespaceName: scope.namespace, releaseBindingName: binding.name }, signal))
  if (!Array.isArray(result.renderedReleases)) throw new ReadError()
  const planes = result.renderedReleases.map(fields).filter(plane => plane.targetPlane === 'dataplane')
  if (planes.length === 0) throw new ReadError('empty')
  const { name, nodes, renderedRelease } = planes[0]
  if (planes.length !== 1 || !token(name) || !Array.isArray(nodes) || nodes.length > 250) throw new ReadError()
  if (!renderedRelease && name !== binding.name) throw new ReadError()
  const { metadata, spec } = fields(renderedRelease)
  const { environmentName, targetPlane, owner } = fields(spec)
  if (renderedRelease && (fields(metadata).name !== name || fields(metadata).namespace !== scope.namespace ||
      fields(owner).componentName !== scope.component || fields(owner).projectName !== scope.project ||
      environmentName !== scope.environment || (targetPlane ?? 'dataplane') !== 'dataplane')) throw new ReadError()
  const visible = nodes.flatMap(input => projectNode(input, scope))
  if (nodes.length && !visible.length) throw new ReadError()
  const projection = renderedRelease ? {
    metadata: { name, namespace: scope.namespace },
    spec: { owner: { componentName: scope.component, projectName: scope.project }, environmentName, targetPlane },
  } : undefined
  // The native event reader accepts no UID or namespace for a node. Include
  // discarded rows and other planes when checking whether a key is ambiguous.
  const all = result.renderedReleases.flatMap(plane => array(fields(plane).nodes).map(fields))
  const eventNodes = visible.filter(node => node.kind !== 'Service' && node.kind !== 'HTTPRoute' &&
    !all.some(other => other.kind === node.kind && other.name === node.name && (other.group ?? '') === node.group &&
      other.version === node.version && (other.uid !== node.uid || other.namespace !== node.namespace)))
  const tree = { bindingName: binding.name, releaseName: binding.releaseName,
    renderedReleases: [{ name, targetPlane: 'dataplane', nodes: visible, renderedRelease: projection }] }
  return { tree, eventNodes }
}

type Snapshot = Awaited<ReturnType<typeof resourceTree>>
type Tree = Snapshot['tree']

export function linkedResource(tree: Tree, source: 'rollout' | 'analysis') {
  const { nodes } = tree.renderedReleases[0]
  const rollouts = nodes.filter(node => node.kind === 'Rollout')
  if (rollouts.length !== 1) throw new ReadError(rollouts.length ? 'unavailable' : 'empty')
  const rollout = rollouts[0]
  const ref = fields(rollout.object.spec.workloadRef)
  if (ref.kind !== 'Deployment' || !nodes.some(node => node.kind === ref.kind && node.name === ref.name &&
    node.namespace === rollout.namespace)) throw new ReadError()
  if (source === 'rollout') return { ...rollout.object, releaseName: tree.releaseName }
  const current = fields(fields(rollout.object.status.canary).currentBackgroundAnalysisRunStatus).name
  const runs = nodes.filter(node => node.kind === 'AnalysisRun' && node.name === current &&
    node.namespace === rollout.namespace && node.object.metadata.ownerReferences.some(owner => owner.uid === rollout.uid))
  if (runs.length !== 1) throw new ReadError()
  return runs[0].object
}

export async function resourceEvents(read: Read, scope: PortalContext, { tree, eventNodes }: Snapshot, signal: AbortSignal) {
  if (!eventNodes.length || eventNodes.length > 12) throw new ReadError()
  return Promise.all(eventNodes.map(async node => {
    const { kind, name, namespace, uid, group, version } = node
    const body = fields(await read('resource-events', {
      namespaceName: scope.namespace, releaseBindingName: tree.bindingName, group, version, kind, name,
    }, signal))
    if (!Array.isArray(body.events)) throw new ReadError()
    const events = body.events.slice(-50).map(raw => ({
      ...pick(raw, 'type', 'reason', 'count'), lastTimestamp: timestamp(fields(raw).lastTimestamp),
    }))
    return { kind, name, namespace, uid, events }
  }))
}

// A binding may surface only the /metrics rejection rule. Verify the separate
// serving rule and backend, never a path guessed from the schema.
export function servingRoutes(tree: Tree, scope: PortalContext) {
  const host = `${scope.environment}-${scope.namespace}${appsGateway.suffix}`
  return tree.renderedReleases[0].nodes.flatMap(({ kind, group, version, object, namespace }) => {
    if (kind !== 'HTTPRoute') return []
    const { metadata, spec, status } = object
    const endpoint = metadata.labels['openchoreo.dev/endpoint-name']
    if (!identifier(endpoint) || metadata.labels['openchoreo.dev/endpoint-visibility'] !== 'external' ||
        !array(spec.hostnames).includes(host)) return []
    const parents = array(status.parents).map(fields)
    if (!Number.isSafeInteger(metadata.generation) || metadata.deletionTimestamp || !parents.some(parent => {
      if (!parent.parentRef) return false
      const accepted = fields(parent.parentRef)
      const conditions = array(parent.conditions).map(fields)
      const current = (type: string, statusValue: string) => {
        const matching = conditions.filter(check => check.type === type)
        return matching.length === 1 && matching[0].status === statusValue &&
          matching[0].observedGeneration === metadata.generation
      }
      return array(spec.parentRefs).map(fields).some(ref =>
        ref.sectionName === accepted.sectionName && ref.port === accepted.port) &&
        current('ResolvedRefs', 'True') && (current('Accepted', 'True') ||
          group === 'gateway.networking.k8s.io' && version === 'v1' && parents.length === 1 &&
          parent.replacedMetricsOnly === true && current('Accepted', 'False'))
    })) return []
    const prefix = `/${scope.component}-${endpoint}`
    return array(spec.rules).map(fields).flatMap(rule => {
      const backends = array(rule.backendRefs).map(fields)
      if (backends.length !== 1 || backends[0].group || backends[0].name !== scope.component ||
          (backends[0].kind ?? 'Service') !== 'Service' || (backends[0].namespace ?? namespace) !== namespace ||
          backends[0].weight === 0) return []
      const serving = array(rule.matches).some(match => {
        const path = fields(fields(match).path)
        return path.type === 'PathPrefix' && path.value === prefix
      })
      return serving ? [{ endpoint, host, prefix, scheme: appsGateway.scheme, port: appsGateway.port,
        releaseName: tree.releaseName }] : []
    })
  })
}
