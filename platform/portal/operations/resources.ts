import type { PortalContext } from '../contract'
import { analysisStatus } from './analysis'
import { choice, count, fields, name, one, records, timestamp } from './fields'
import type { Fields } from './fields'
import { observed, progressOf } from './progress'

export function ownedBy(spec: Fields, scope: PortalContext) {
  const owner = fields(spec.owner)
  return owner.projectName === scope.project && owner.componentName === scope.component
}

export function componentOf(data: unknown, scope: PortalContext) {
  const { metadata, spec, kind } = fields(data)
  if ((kind && kind !== 'Component') ||
      fields(metadata).namespace !== scope.namespace || fields(metadata).name !== scope.component ||
      fields(fields(spec).owner).projectName !== scope.project) return undefined
  const annotation = fields(fields(metadata).annotations)['backstage.io/owner']
  const owner = typeof annotation === 'string' && /^group:[a-z0-9-]+\/[a-z0-9-]+$/.test(annotation) &&
    annotation.length <= 133 ? annotation : undefined
  return { owner, rolloutService: fields(fields(spec).componentType).name === 'deployment/rollout-service' }
}

const conditionTypes = [
  'Ready', 'ResourcesReady', 'ReleaseSynced', 'ConnectionsResolved', 'ResourceDependenciesReady',
] as const

export const constraints = [
  'enforce-vulnerability-scanning', 'enforce-code-coverage-simple', 'enforce-falco-root-prevention',
  'production-requires-argo-rollouts', 'ns-must-have-gk', 'protect-cell-environment-labels',
] as const

// Only a rejection reported by this binding can establish a policy failure.
// Gatekeeper also emits FailedAdmission events for separate server dry runs.
function rejection(item: Fields) {
  const message = typeof item.message === 'string' ? item.message.slice(0, 4096) : ''
  if (item.dryRun === true || /dry[ -]?run/i.test(message)) return undefined
  const denied = choice(item.reason, ['AdmissionDenied', 'AdmissionRejected', 'FailedAdmission', 'PolicyDenied'])
  if (!denied && !message.includes('admission webhook "validation.gatekeeper.sh" denied the request')) {
    return undefined
  }
  const constraint = choice(item.constraint, constraints) ??
    constraints.find(policy => message.includes('[' + policy + ']'))
  return { constraint }
}

export function bindingOf(data: unknown, scope: PortalContext) {
  const raw = fields(data)
  const metadata = fields(raw.metadata)
  const spec = fields(raw.spec)
  const status = fields(raw.status)
  const binding = name(metadata.name)
  if ((raw.kind && raw.kind !== 'ReleaseBinding') || !binding || metadata.namespace !== scope.namespace ||
      spec.environment !== scope.environment || !ownedBy(spec, scope)) return undefined

  // The binding summary can carry the observed generation only on Ready.
  // Capture it before discarding any conditions for an older spec.
  const rawConditions = records(status.conditions).filter(item =>
    choice(item.type, conditionTypes) && (item.releaseName === undefined || item.releaseName === spec.releaseName))
  const ready = one(rawConditions.filter(item => item.type === 'Ready'))
  const observedGeneration = count(status.observedGeneration) ?? count(ready?.observedGeneration)
  const desiredGeneration = count(metadata.generation)
  // A newer condition can arrive before Ready on a summary without metadata.generation.
  const generation = desiredGeneration ?? rawConditions.reduce<number | undefined>((latest, item) => {
    const seen = count(item.observedGeneration)
    return seen !== undefined && (latest === undefined || seen > latest) ? seen : latest
  }, observedGeneration)
  const updated = timestamp(status.lastSpecUpdateTime)
  const conditions = rawConditions.flatMap(item => {
    const type = choice(item.type, conditionTypes)
    const state = choice(item.status, ['True', 'False', 'Unknown'])
    const observed = count(item.observedGeneration) ?? count(status.observedGeneration)
    if (!type || !state || (generation !== undefined && observed !== generation)) return []
    const at = timestamp(item.lastTransitionTime)
    const previous = desiredGeneration === undefined && !item.releaseName && updated && at && at < updated
    return [{
      type, state, at,
      denial: !previous && state === 'False' && name(spec.releaseName) ? rejection(item) : undefined,
    }]
  })
  return {
    name: binding,
    release: name(spec.releaseName),
    conditions,
    ready: one(conditions.filter(item => item.type === 'Ready'))?.state,
    updated,
    reconciled: desiredGeneration !== undefined && desiredGeneration === observedGeneration,
    pending: (observedGeneration !== undefined && generation !== observedGeneration) ||
      conditions.some(item => item.type === 'ReleaseSynced' && item.state !== 'True'),
  }
}

export type Binding = NonNullable<ReturnType<typeof bindingOf>>

const kinds = ['Deployment', 'ReplicaSet', 'Pod', 'Rollout', 'AnalysisRun', 'HTTPRoute', 'Service'] as const
type Kind = typeof kinds[number]
export type Reference = { kind: Kind, name: string, namespace: string, uid: string }

function reference(raw: Fields, fallbackNamespace?: string): Reference | undefined {
  const kind = choice(raw.kind, kinds)
  const resource = name(raw.name)
  const namespace = name(raw.namespace ?? fallbackNamespace)
  // Kubernetes UIDs are opaque. Unlike DNS names, case is significant.
  const uid = typeof raw.uid === 'string' && /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,252}$/.test(raw.uid)
    ? raw.uid : undefined
  if (kind && resource && namespace && uid) return { kind, name: resource, namespace, uid }
  return undefined
}

export function sameResource(a: Reference, b: Reference) {
  return a.uid === b.uid && a.kind === b.kind && a.name === b.name && a.namespace === b.namespace
}

const waitingReasons = [
  'ImagePullBackOff', 'ErrImagePull', 'InvalidImageName', 'CrashLoopBackOff',
  'CreateContainerConfigError', 'CreateContainerError', 'RunContainerError',
] as const

function serviceRefs(spec: Fields, namespace: string) {
  const refs = new Map<string, { name: string, namespace: string, port?: number }>()
  for (const rule of records(spec.rules)) {
    for (const ref of records(rule.backendRefs)) {
      if ((ref.kind ?? 'Service') !== 'Service' || (ref.group ?? '') !== '') continue
      const service = name(ref.name)
      const target = name(ref.namespace ?? namespace)
      const port = count(ref.port)
      if (!service || !target || (ref.port !== undefined && (!port || port > 65535))) continue
      refs.set([target, service, port].join('/'), { name: service, namespace: target, port })
    }
  }
  return [...refs.values()]
}

function resourceOf(node: Fields, scope: PortalContext) {
  const ref = reference(node)
  if (!ref) return undefined
  const object = fields(node.object)
  const metadata = fields(object.metadata)
  if ((object.kind !== undefined && object.kind !== ref.kind) ||
      (metadata.name !== undefined && metadata.name !== ref.name) ||
      (metadata.namespace !== undefined && metadata.namespace !== ref.namespace) ||
      (metadata.uid !== undefined && metadata.uid !== ref.uid)) return undefined

  const labels = fields(metadata.labels)
  for (const [key, value] of Object.entries(scope)) {
    const label = labels['openchoreo.dev/' + key]
    if (label !== undefined && label !== value) return undefined
  }
  const status = fields(object.status)
  const parents = [...records(node.parentRefs), ...records(metadata.ownerReferences)]
    .filter(parent => parent.controller !== false)
    .map(parent => reference(parent, ref.namespace))
    .filter((parent): parent is Reference => parent?.namespace === ref.namespace)
    .filter((parent, index, all) => all.findIndex(other => sameResource(parent, other)) === index)
  const annotations = fields(metadata.annotations)
  const spec = fields(object.spec)
  const workload = fields(spec.workloadRef)
  const revision = annotations['deployment.kubernetes.io/revision']
  const progress = ref.kind === 'Rollout' ? progressOf(metadata, spec, status) : undefined
  const ready = one(records(status.conditions).filter(item => item.type === 'Ready'))
  const fresh = observed(metadata, status)
  const containers = [...records(status.initContainerStatuses), ...records(status.containerStatuses)]
  const waiting = containers.flatMap(container => {
    const reason = choice(fields(fields(container.state).waiting).reason, waitingReasons)
    return reason ? [reason] : []
  })
  return {
    ...ref,
    parents,
    revision: fresh && typeof revision === 'string' && /^\d{1,15}$/.test(revision) ? revision : undefined,
    hash: name(labels['rollouts-pod-template-hash']),
    endpoint: name(labels['openchoreo.dev/endpoint-name']),
    backends: ref.kind === 'HTTPRoute' ? serviceRefs(spec, ref.namespace) : [],
    ports: ref.kind === 'Service' ? records(spec.ports).flatMap(item => {
      const port = count(item.port)
      return port && port <= 65535 ? [port] : []
    }) : [],
    hasWorkloadRef: spec.workloadRef !== undefined,
    workload: workload.kind === 'Deployment' && workload.apiVersion === 'apps/v1'
      ? name(workload.name) : undefined,
    generation: count(metadata.generation),
    desired: count(spec.replicas),
    replicas: fresh ? count(status.replicas) : undefined,
    ready: fresh ? count(status.readyReplicas) : undefined,
    podReady: choice(ready?.status, ['True', 'False']),
    progress,
    analysis: ref.kind === 'AnalysisRun' ? analysisStatus(status) : undefined,
    candidate: progress?.current,
    created: timestamp(node.createdAt ?? metadata.creationTimestamp),
    terminating: Boolean(metadata.deletionTimestamp),
    waiting: [...new Set(waiting)],
  }
}

export type Resource = NonNullable<ReturnType<typeof resourceOf>>

export function parentOf(child: Resource, kind: Kind, nodes: Resource[]) {
  const ref = one(child.parents.filter(parent => parent.kind === kind))
  return ref && nodes.find(node => sameResource(node, ref))
}

export function deploymentOf(nodes: Resource[]) {
  return one(nodes.filter(node => node.kind === 'Deployment' && !node.terminating))
}

export function rolloutOf(nodes: Resource[]) {
  const deployment = deploymentOf(nodes)
  const rollout = one(nodes.filter(node => node.kind === 'Rollout' && !node.terminating))
  const seen = rollout?.progress?.workloadGeneration
  if (deployment?.generation !== undefined && seen && seen !== String(deployment.generation)) return undefined
  if (deployment && rollout && rollout.workload === deployment.name &&
      rollout.namespace === deployment.namespace && rollout.name === deployment.name) return rollout
  return undefined
}

// A host may expose a full Rollout separately from a reduced tree. It can
// complete a visible reference but never select a Rollout by label alone.
export function partialRollout(nodes: Resource[]) {
  const deployment = deploymentOf(nodes)
  const rollout = one(nodes.filter(node => node.kind === 'Rollout' && !node.terminating))
  return deployment && rollout && deployment.name === rollout.name &&
    deployment.namespace === rollout.namespace && !rollout.hasWorkloadRef ? rollout : undefined
}

export function completeRollout(data: unknown, scope: PortalContext, binding: Binding, partial: Resource) {
  const object = fields(data)
  if (object.kind !== 'Rollout' || (object.releaseName !== undefined && object.releaseName !== binding.release)) {
    return undefined
  }
  const rollout = resourceOf({ ...fields(object.metadata), kind: object.kind, object }, scope)
  if (!rollout || !sameResource(rollout, partial) || rollout.workload !== partial.name ||
      (partial.generation !== undefined && partial.generation !== rollout.generation)) return undefined
  return rollout
}

export function matchingRuns(rollout: Resource, nodes: Resource[], binding: Binding) {
  const ref = rollout.progress?.analysis
  return nodes.filter(node => node.kind === 'AnalysisRun' && !node.terminating &&
    (!ref || node.name === ref.name) && node.hash && node.hash === rollout.candidate &&
    (ref || !binding.updated || !node.created || node.created >= binding.updated) &&
    parentOf(node, 'Rollout', [rollout]) === rollout)
}

export function linkedAnalysis(rollout: Resource, run: Resource | undefined, binding: Binding) {
  const ref = rollout.progress?.analysis
  if (!run?.analysis || (!run.analysis.phase && !run.analysis.metrics.length) ||
      (ref?.phase && ref.phase !== run.analysis.phase)) return undefined
  if (!ref && (!binding.updated || !run.created)) return undefined
  return { ...run.analysis, name: run.name }
}

export function analysisOf(data: unknown, scope: PortalContext, rollout: Resource, binding: Binding, nodes: Resource[]) {
  const object = fields(data)
  const metadata = fields(object.metadata)
  if (object.kind !== 'AnalysisRun') return undefined
  const node = resourceOf({ ...metadata, kind: object.kind, object }, scope)
  if (!node) return undefined
  // A supplemental read can complete a partial run, never hide a second match.
  const partial = nodes.find(item => item.uid === node.uid)
  if (partial && (!sameResource(node, partial) || partial.terminating ||
      (partial.hash && partial.hash !== node.hash) || (partial.created && partial.created !== node.created))) {
    return undefined
  }
  const matches = matchingRuns(rollout, [...nodes.filter(item => item !== partial), node], binding)
  return one(matches) === node ? linkedAnalysis(rollout, node, binding) : undefined
}

export function treeOf(data: unknown, scope: PortalContext, binding: Binding) {
  const tree = fields(data)
  if (tree.bindingName !== binding.name || tree.releaseName !== binding.release) return undefined
  const plane = one(records(tree.renderedReleases).filter(item => item.targetPlane === 'dataplane'))
  if (!plane || !name(plane.name) || !Array.isArray(plane.nodes) || plane.nodes.length > 500) return undefined
  // RenderedRelease names and ComponentRelease names are different identifiers.
  if (plane.renderedRelease === undefined) {
    if (plane.name !== binding.name) return undefined
  } else {
    const rendered = fields(plane.renderedRelease)
    const metadata = fields(rendered.metadata)
    const spec = fields(rendered.spec)
    if (metadata.name !== plane.name || metadata.namespace !== scope.namespace || !ownedBy(spec, scope) ||
        spec.environmentName !== scope.environment || (spec.targetPlane ?? 'dataplane') !== plane.targetPlane) {
      return undefined
    }
  }
  const nodes = records(plane.nodes).map(node => resourceOf(node, scope)).filter((node): node is Resource => !!node)
  if (new Set(nodes.map(node => node.uid)).size !== nodes.length) return undefined
  return nodes
}

const warningReasons = [
  ...waitingReasons, 'Failed', 'BackOff', 'FailedMount', 'FailedScheduling', 'Unhealthy',
  'FailedCreate', 'FailedToRetrieveImagePullSecret',
] as const

export function eventsOf(data: unknown, resources: Resource[], binding: Binding) {
  if (!Array.isArray(data)) return undefined
  const covered = new Set<string>()
  const warnings = records(data).flatMap(batch => {
    const ref = reference(batch)
    const resource = ref && resources.find(node => sameResource(node, ref))
    if (!resource || !Array.isArray(batch.events)) return []
    covered.add(resource.uid)
    return records(batch.events).flatMap(event => {
      const reason = choice(event.reason, warningReasons)
      const at = timestamp(event.lastTimestamp ?? event.firstTimestamp)
      if (!at || (binding.updated && at < binding.updated) || (resource.created && at < resource.created)) return []
      if (event.type !== 'Warning' || !reason || event.dryRun === true) return []
      return [{ uid: resource.uid, reason, count: count(event.count) || 1, at }]
    })
  })
  return { warnings, covered }
}
export type Warning = NonNullable<ReturnType<typeof eventsOf>>['warnings'][number]
