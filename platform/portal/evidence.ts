import { parseDocument } from 'yaml'
import { bounded, fields, identifier, ReadError, timestamp, type Fields, type Read } from './access'
import { resultData, type Binding } from './bindings'
import type { PortalContext } from './contract'

// Review each public workflow before enabling anonymous requests. Never derive
// an external destination or a URL parameter from a selected service or release.
const publicWorkflows = [
  { namespace: 'team-payments', project: 'payments', component: 'osp-smoke-api',
    repository: 'u-ways/osp-smoke-api', workflow: 'CI.yml', branch: 'main',
    record: 'releases/team-payments/osp-smoke-api/production.yaml' },
]

type Identity = { component: unknown, catalogueRepository: unknown, release: unknown }

function publicWorkflow(scope: PortalContext) {
  return publicWorkflows.find(item => item.namespace === scope.namespace &&
    item.project === scope.project && item.component === scope.component)
}

function verifiedCommit(repository: string, { component, catalogueRepository, release }: Identity) {
  const annotations = fields(fields(fields(component).metadata).annotations)
  const workload = fields(fields(fields(release).spec).workload)
  const source = fields(workload.source)
  const commit = source.commit
  if (annotations['github.com/project-slug'] !== repository ||
      (catalogueRepository !== undefined && catalogueRepository !== repository) ||
      source.repository !== `https://github.com/${repository}` ||
      typeof commit !== 'string' || !/^[a-f0-9]{40}$/.test(commit) ||
      fields(workload.container).image !== `ghcr.io/${repository}:${commit}`) throw new ReadError()
  return commit
}

// Bypass authenticated Backstage fetch. Bound the decoded stream even if
// Content-Length is missing or describes the compressed response.
async function publicJson(url: string, signal: AbortSignal, limit: number): Promise<unknown> {
  signal.throwIfAborted()
  const response = await bounded(fetch(url, {
    credentials: 'omit', redirect: 'error', referrerPolicy: 'no-referrer', cache: 'no-store', signal,
  }), signal)
  if (!response.ok || !response.body || Number(response.headers.get('content-length')) > limit) throw new ReadError()
  const stream = response.body.getReader()
  const decoder = new TextDecoder('utf-8', { fatal: true })
  let text = ''
  try {
    for (;;) {
      const { done, value } = await bounded(stream.read(), signal)
      if (done) return JSON.parse(text + decoder.decode())
      limit -= value.byteLength
      if (limit < 0) throw new ReadError()
      text += decoder.decode(value, { stream: true })
    }
  } finally {
    void stream.cancel().catch(() => {})
  }
}

export async function readBuilds(scope: PortalContext, component: unknown, catalogueRepository: unknown,
                                 release: unknown, parent: AbortSignal) {
  const approved = publicWorkflow(scope)
  if (!approved) throw new ReadError()
  const { repository, workflow, branch } = approved
  const commit = verifiedCommit(repository, { component, catalogueRepository, release })
  const signal = AbortSignal.any([parent, AbortSignal.timeout(5000)])
  const url = `https://api.github.com/repos/${repository}/actions/workflows/${workflow}/runs` +
    `?event=push&branch=${branch}&per_page=50`
  const runs = fields(await publicJson(url, signal, 2_000_000)).workflow_runs
  if (!Array.isArray(runs) || runs.length > 50) throw new ReadError()
  return runs.flatMap(raw => {
    const run = fields(raw)
    const project = fields(run.repository)
    const head = fields(run.head_repository)
    const at = timestamp(run.run_started_at)
    if (project.full_name !== repository || project.private !== false ||
        head.full_name !== repository || head.private !== false ||
        run.head_sha !== commit || run.path !== `.github/workflows/${workflow}` ||
        run.head_branch !== branch || run.event !== 'push' || !at ||
        typeof run.id !== 'number' || !Number.isSafeInteger(run.id) || run.id < 1) return []
    const actor = fields(run.triggering_actor).login
    const outcome = run.status === 'completed' ? run.conclusion : run.status
    return [{
      repository, commit, at, id: run.id,
      actor: typeof actor === 'string' && /^[a-zA-Z0-9-]{1,39}(?:\[bot\])?$/.test(actor) ? actor : undefined,
      outcome: typeof outcome === 'string' && /^[a-z_]{1,30}$/.test(outcome) ? outcome : undefined,
    }]
  })
}

async function productionTarget(path: string, scope: PortalContext, binding: Binding, parent: AbortSignal) {
  const signal = AbortSignal.any([parent, AbortSignal.timeout(6000)])
  const api = 'https://api.github.com/repos/u-ways/oss-platform'
  const commits = await publicJson(`${api}/commits?sha=main&path=${path}&per_page=1`, signal, 65_536)
  if (!Array.isArray(commits) || commits.length !== 1) throw new ReadError()
  const { sha, commit, url } = fields(commits[0])
  const at = timestamp(fields(fields(commit).committer).date)
  if (!at || typeof sha !== 'string' || !/^[a-f0-9]{40}$/.test(sha) || url !== `${api}/commits/${sha}`) throw new ReadError()
  // Only the public platform commit selected above may enter the second URL.
  const pinned = `${api}/contents/${path}?ref=${sha}`
  const file = fields(await publicJson(pinned, signal, 65_536))
  if (file.type !== 'file' || file.path !== path || file.url !== pinned || file.encoding !== 'base64' ||
      typeof file.content !== 'string') throw new ReadError()
  const bytes = Uint8Array.from(atob(file.content), char => char.charCodeAt(0))
  if (bytes.length !== file.size || bytes.length > 32_768) throw new ReadError()
  const parsed = parseDocument(new TextDecoder('utf-8', { fatal: true }).decode(bytes), {
    schema: 'core', logLevel: 'silent', prettyErrors: false, resolveKnownTags: false,
  })
  if (parsed.errors.length || parsed.warnings.length) throw new ReadError()
  const doc = fields(parsed.toJS({ maxAliasCount: 0 }))
  const meta = fields(doc.metadata)
  const spec = fields(doc.spec)
  const owner = fields(spec.owner)
  if (doc.apiVersion !== 'openchoreo.dev/v1alpha1' || doc.kind !== 'ReleaseBinding' ||
      meta.namespace !== scope.namespace || meta.name !== binding.name || spec.environment !== 'production' ||
      owner.projectName !== scope.project || owner.componentName !== scope.component ||
      !identifier(spec.releaseName) || !spec.releaseName.startsWith(`${scope.component}-`)) throw new ReadError()
  return { kind: 'target', environment: 'production', release: spec.releaseName, at }
}

export async function readHistory(read: Read, scope: PortalContext, binding: Binding, signal: AbortSignal,
                                  identity: () => Promise<Identity>) {
  const { items } = resultData(await read('component-releases', {
    namespaceName: scope.namespace, componentName: scope.component,
  }, signal))
  if (!Array.isArray(items) || items.length > 1000) throw new ReadError()
  // Snapshot creation is component-wide. It cannot prove that a release was
  // applied to the selected environment. Never forward workload payloads.
  const snapshots = items.flatMap(raw => {
    const { metadata, spec } = fields(raw)
    const { namespace, name, creationTimestamp } = fields(metadata)
    const owner = fields(fields(spec).owner)
    const at = timestamp(creationTimestamp)
    if (!at || !identifier(name) || namespace !== scope.namespace ||
        owner.projectName !== scope.project || owner.componentName !== scope.component) return []
    return [{ kind: 'snapshot', at, release: name }]
  }).sort((a, b) => Date.parse(b.at) - Date.parse(a.at))
  const records: Fields[] = snapshots.filter((row, index) => index < 10 || row.release === binding.releaseName)
  const approved = publicWorkflow(scope)
  if (approved && scope.environment === 'production' && binding.environment === 'production' && binding.conditions.length) {
    try {
      const verified = await identity()
      if (fields(fields(verified.release).metadata).name !== binding.releaseName) throw new ReadError()
      verifiedCommit(approved.repository, verified)
      records.push(await productionTarget(approved.record, scope, binding, signal))
    } catch {
      // The independent Git target is optional. Preserve permitted OpenChoreo evidence.
      signal.throwIfAborted()
    }
  }
  const updated = binding.lastSpecUpdateTime
  if (!updated) return records
  const current = { release: binding.releaseName, environment: binding.environment }
  records.push({ ...current, kind: 'binding', at: updated })
  // A Ready condition can survive a change in release. Only a transition
  // since the current spec update can describe this binding revision.
  const ready = binding.conditions.find(row => row.type === 'Ready')
  const at = timestamp(ready?.lastTransitionTime)
  if (at && Date.parse(at) >= Date.parse(updated) && (ready?.status === 'True' || ready?.status === 'False')) {
    records.push({ ...current, kind: 'readiness', at, outcome: ready.status === 'True' ? 'ready' : 'not_ready' })
  }
  return records
}
