import type { PortalContext } from '../contract'
import type { Investigation } from './read'
import { deploymentOf, parentOf, rolloutOf } from './resources'
import type { Binding, constraints, Resource, Warning } from './resources'

type Constraint = typeof constraints[number]
export const remediation: Record<Constraint, string> = {
  'enforce-vulnerability-scanning': 'Check the scan for the published image. Fix blocking vulnerabilities and publish the scan result for that tag.',
  'enforce-code-coverage-simple': 'Check coverage for the exact commit and the full commit SHA on the workload.',
  'enforce-falco-root-prevention': 'Check that every container runs as a non-root user with a non-zero user ID.',
  'production-requires-argo-rollouts': 'Check the rollout-service component type. Production needs a canary Rollout and a parked Deployment.',
  'ns-must-have-gk': 'Ask the platform owner to check the required namespace labels.',
  'protect-cell-environment-labels': 'Ask the platform owner to check the environment labels on the cell namespace.',
}

const imageCheck = 'Check the published image tag and package visibility for this environment.'
const containerCheck = 'Check the container settings and the referenced configuration in this environment.'
const guidance: Record<Resource['waiting'][number], [string, string]> = {
  ImagePullBackOff: ['The pod cannot pull its image', imageCheck],
  ErrImagePull: ['The image pull failed', imageCheck],
  InvalidImageName: ['The image name is invalid', 'Check the image repository, tag and digest in the release.'],
  CrashLoopBackOff: ['The container keeps restarting', 'Check the previous container logs for the first startup error.'],
  CreateContainerConfigError: ['Container configuration failed', containerCheck],
  CreateContainerError: ['The container could not be created', containerCheck],
  RunContainerError: ['The container could not start', 'Check its startup command, permissions and recent events.'],
}

export type Finding = {
  title: string
  reason: string
  resource: string
  next: string
  at?: string
  count?: number
  denial?: { constraint?: Constraint }
  inspect?: 'canary' | 'architecture'
}

export function currentPods(data: Investigation, context: PortalContext) {
  const { resources } = data
  const production = context.environment === 'production' && data.component?.rolloutService
  const controller = production ? rolloutOf(resources) : deploymentOf(resources)
  if (!controller) return []
  return resources.filter(pod => {
    if (pod.kind !== 'Pod' || pod.terminating) return false
    const set = parentOf(pod, 'ReplicaSet', resources)
    if (!set || set.terminating || parentOf(set, controller.kind, resources) !== controller) return false
    return production
      ? !!controller.candidate && set.hash === controller.candidate && (!pod.hash || pod.hash === set.hash)
      : !!controller.revision && set.revision === controller.revision
  })
}

function latestFirst(a: Finding, b: Finding) {
  return (b.at ?? '').localeCompare(a.at ?? '') ||
    a.resource.localeCompare(b.resource) || a.reason.localeCompare(b.reason)
}

function sameFailure(reason: string, warning: string) {
  return reason === warning ||
    (reason === 'ImagePullBackOff' && warning === 'ErrImagePull') ||
    (reason === 'ErrImagePull' && warning === 'ImagePullBackOff')
}

function podFindings(pod: Resource, warnings: Warning[]): Finding[] {
  const reasons = pod.waiting.filter(reason => reason !== 'ErrImagePull' || !pod.waiting.includes('ImagePullBackOff'))
  return reasons.map(reason => {
    const [title, next] = guidance[reason]
    const matching = warnings.filter(warning => warning.uid === pod.uid && sameFailure(reason, warning.reason))
    const at = matching.flatMap(warning => warning.at ? [warning.at] : []).sort().at(-1)
    return {
      title, reason, resource: 'Pod ' + pod.name, next, at,
      count: matching.reduce((sum, warning) => sum + warning.count, 0),
    }
  })
}

function bindingFindings(binding: Binding): Finding[] {
  return binding.conditions.filter(condition => condition.state === 'False').map(condition => {
    const finding: Finding = {
      title: 'The binding is not ready', reason: condition.type + ' is false',
      resource: 'ReleaseBinding ' + binding.name, at: condition.at,
      next: 'Inspect the binding conditions and current resource events for this release.',
    }
    if (condition.denial) {
      finding.title = 'Admission blocked this release'
      finding.next = 'Check the rejected resource against the admission policy.'
      finding.denial = condition.denial
    } else if (condition.type === 'ConnectionsResolved' || condition.type === 'ResourceDependenciesReady') {
      finding.title = condition.type === 'ConnectionsResolved'
        ? 'A connection is unresolved' : 'A resource dependency is not ready'
      finding.next = 'Check the declared dependencies and endpoint names in this project.'
      finding.inspect = 'architecture'
    }
    return finding
  })
}

function rolloutFindings(data: Investigation, context: PortalContext): Finding[] {
  if (context.environment !== 'production' || !data.component?.rolloutService) return []
  const rollout = rolloutOf(data.resources)
  const progress = rollout?.progress
  if (!rollout || !progress || (!progress.aborted && progress.phase !== 'Degraded')) return []
  return [{
    title: progress.aborted ? 'The canary was aborted' : 'The Rollout reports Degraded',
    reason: progress.aborted ? 'Aborted' : 'Degraded',
    resource: 'Rollout ' + rollout.name, at: progress.abortedAt,
    next: 'Check stable readiness, any remaining candidate pods and the bound release.',
    inspect: 'canary',
  }]
}

export function diagnose(data: Investigation, context: PortalContext) {
  const binding = data.binding
  const conditions = binding ? bindingFindings(binding).sort(latestFirst) : []
  const pods = currentPods(data, context)
  const byId = new Map(pods.map(pod => [pod.uid, pod]))
  const warnings = data.warnings.flatMap(warning => {
    const pod = byId.get(warning.uid)
    return pod ? [{ ...warning, pod }] : []
  })
  const failures = [...pods.flatMap(pod => podFindings(pod, warnings)),
    ...rolloutFindings(data, context)].sort(latestFirst)
  const primary = conditions.find(item => item.denial) ?? failures[0] ?? conditions[0]

  // BackOff and Failed can have many causes. Keep them available as evidence,
  // but never use an event alone to diagnose a failure.
  const supporting = new Map<string, { pod: string, reason: string, at: string, count: number }>()
  for (const warning of warnings) {
    const { pod } = warning
    if (pod.waiting.some(reason => sameFailure(reason, warning.reason))) continue
    const key = warning.uid + '/' + warning.reason
    const previous = supporting.get(key)
    supporting.set(key, {
      pod: pod.name, reason: warning.reason, count: (previous?.count ?? 0) + warning.count,
      at: previous && previous.at > warning.at ? previous.at : warning.at,
    })
  }
  return {
    primary, failures: failures.filter(item => item !== primary),
    warnings: [...supporting.values()].sort((a, b) => b.at.localeCompare(a.at)),
  }
}
