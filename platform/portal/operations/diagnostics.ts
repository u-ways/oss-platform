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

function podFindings(pod: Resource, warnings: Warning[]): Finding[] {
  return pod.waiting.map(reason => {
    const [title, next] = guidance[reason]
    const matching = warnings.filter(warning => warning.uid === pod.uid &&
      (warning.reason === reason || (reason === 'ImagePullBackOff' && warning.reason === 'ErrImagePull')))
    const at = matching.flatMap(warning => warning.at ? [warning.at] : []).sort().at(-1)
    return {
      title, reason, resource: 'Pod ' + pod.name, next, at,
      count: matching.reduce((sum, warning) => sum + warning.count, 0),
    }
  })
}

function bindingFindings(binding: Binding): Finding[] {
  return binding.conditions.filter(condition => condition.state === 'False').map(condition => ({
    title: condition.denial ? 'Admission blocked this release' : 'The binding is not ready',
    reason: condition.type + ' is false',
    resource: 'ReleaseBinding ' + binding.name,
    next: condition.denial ? 'Check the rejected resource against the admission policy.'
      : 'Inspect the binding conditions and current resource events for this release.',
    denial: condition.denial, at: condition.at,
  }))
}

export function diagnose(data: Investigation, context: PortalContext) {
  const binding = data.binding
  const conditions = binding ? bindingFindings(binding).sort(latestFirst) : []
  const pods = currentPods(data, context)
  const byId = new Map(pods.map(pod => [pod.uid, pod]))
  const warnings = data.warnings.flatMap(warning => {
    const pod = byId.get(warning.uid)
    if (!pod || !warning.at || (binding?.updated && warning.at < binding.updated) ||
        (pod.created && warning.at < pod.created)) return []
    return [{ ...warning, pod, at: warning.at }]
  })
  const failures = pods.flatMap(pod => podFindings(pod, warnings)).sort(latestFirst)
  const primary = conditions.find(item => item.denial) ?? failures[0] ?? conditions[0]

  // BackOff and Failed can have many causes. Keep them available as evidence,
  // but only an observed waiting state can lead the diagnosis.
  const supporting = new Map<string, { pod: string, reason: string, at: string, count: number }>()
  for (const warning of warnings) {
    const { pod } = warning
    if (pod.waiting.some(reason => reason === warning.reason) ||
        (warning.reason === 'ErrImagePull' && pod.waiting.includes('ImagePullBackOff'))) continue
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
