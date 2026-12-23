import type { PortalContext } from '../contract'
import { endpoints } from './endpoints'
import { configurationChanges } from './settings'
import { fields, hasOwner, items, name, timestamp } from './source'
import type { Fields, Reader, Reading } from './source'

function current(meta: Fields, observed: unknown) {
  if (observed === undefined || meta.generation === undefined) return true
  return Number.isSafeInteger(meta.generation) && String(observed) === String(meta.generation)
}

function binding(data: Fields, context: PortalContext) {
  const meta = fields(data.metadata)
  const spec = fields(data.spec)
  const status = fields(data.status)
  if (meta.namespace !== context.namespace || !hasOwner(spec, context) ||
      spec.environment !== context.environment || !name(meta.name)) return

  const all = items(status.conditions).map(fields)
  const conditions = all.filter(item => current(meta, item.observedGeneration ?? status.observedGeneration))
  const ready = conditions.filter(item => item.type === 'Ready')
  const condition = ready.length === 1 ? ready[0] : undefined
  const suspended = conditions.some(item =>
    item.type === 'ResourcesReady' && item.reason === 'ReadyWithSuspendedResources')
  const reconciled = (spec.state === undefined || spec.state === 'Active') &&
    current(meta, status.observedGeneration) && (condition !== undefined || !all.some(item => item.type === 'Ready'))
  let health = 'Unknown'
  if (condition?.status === 'True') health = suspended ? 'Suspended' : 'Ready'
  if (condition?.status === 'False') health = 'Not ready'
  return {
    name: name(meta.name),
    release: name(spec.releaseName),
    changes: configurationChanges(data.configurationChanges),
    reconciled,
    boundAt: reconciled ? timestamp(status.lastSpecUpdateTime) : undefined,
    health: reconciled ? health : 'Unknown',
    serving: reconciled && (!condition || condition.status === 'True') && (!suspended || context.environment === 'production'),
  }
}

function release(data: Fields, context: PortalContext, releaseName: string) {
  const meta = fields(data.metadata)
  const spec = fields(data.spec)
  if (meta.namespace !== context.namespace || meta.name !== releaseName || !hasOwner(spec, context)) return
  const workload = fields(spec.workload)
  const source = fields(workload.source)
  const image = fields(workload.container).image
  return {
    image: typeof image === 'string' && /^[\w./:-]{1,512}(?:@sha256:[a-f0-9]{64})?$/i.test(image) ? image : undefined,
    repository: source.repository,
    commit: fullCommit(source.commit),
    authoredAt: timestamp(source.authoredAt),
    endpoints: endpoints(workload.endpoints),
  }
}

export function fullCommit(value: unknown) {
  if (typeof value === 'string' && /^[0-9a-f]{40}$/i.test(value)) return value.toLowerCase()
  return undefined
}

type Binding = NonNullable<ReturnType<typeof binding>>
export type Release = NonNullable<ReturnType<typeof release>>

// Only a Rollout linked by the host to this binding can describe production.
// Its namespace is the data plane's. The label carries the control-plane namespace.
function rollout(data: Fields, context: PortalContext, bound: Binding) {
  const meta = fields(data.metadata)
  const labels = fields(meta.labels)
  const ref = fields(fields(data.spec).workloadRef)
  const status = fields(data.status)
  if (labels['openchoreo.dev/namespace'] !== context.namespace ||
      labels['openchoreo.dev/component'] !== context.component ||
      labels['openchoreo.dev/environment'] !== context.environment ||
      (labels['openchoreo.dev/project'] ?? context.project) !== context.project ||
      data.releaseName !== bound.release || meta.deletionTimestamp != null ||
      (data.bindingName ?? bound.name) !== bound.name ||
      ref.kind !== 'Deployment' || !name(meta.name) || ref.name !== meta.name) return
  if (!current(meta, status.observedGeneration)) return 'Unknown'
  const phase = status.phase
  return typeof phase === 'string' && ['Healthy', 'Progressing', 'Paused', 'Degraded', 'Unknown'].includes(phase)
    ? phase : 'Unknown'
}

export type Deployment = {
  context: PortalContext
  binding: Reading<Binding>
  release?: Reading<Release>
  rollout?: Reading<string>
  health: string
}

export async function deployment(read: Reader, context: PortalContext, withHealth = true): Promise<Deployment> {
  const result = await read('binding', data => binding(fields(data), context))
  const bound = result.data
  const releaseName = bound?.release
  if (!bound || !releaseName) {
    return { context, binding: result, health: result.state === 'empty' ? 'Unbound' : 'Unknown' }
  }
  const production = context.environment === 'production'
  const [snapshot, observed] = await Promise.all([
    read('release', data => release(fields(data), context, releaseName)),
    production && withHealth ? read('rollout', data => rollout(fields(data), context, bound)) : undefined,
  ])
  let health = production ? observed?.data : bound.health
  if (!bound.reconciled || result.state !== 'ready' || observed?.state === 'stale') health = undefined
  return { context, binding: result, release: snapshot, rollout: observed, health: health ?? 'Unknown' }
}
