import { useEffect, useMemo, useRef, useState } from 'react'
import type { PortalProps } from '../contract'
import { ArchitectureView } from './ArchitectureView'
import { CanaryView } from './CanaryView'
import { DiagnosticsView } from './DiagnosticsView'
import { ReleaseLink, Sources } from './evidence'
import type { ViewProps } from './evidence'
import { investigate, validSelection } from './read'
import type { Investigation } from './read'

function InvestigationView(props: ViewProps) {
  const { context, view, data } = props
  if (!data.binding) {
    const selection = data.component ? data.sources.binding : data.sources.component
    if (view === 'architecture' && data.component && selection?.state === 'empty') return <section className="osp-card">
      <h2>Observed</h2>
      <p>No release binding in {context.environment}. No runtime relationships could be verified.</p>
    </section>
    if (selection?.state === 'denied') return <h2>Check your access</h2>
    if (selection?.state === 'unavailable' || selection?.state === 'stale') {
      return <h2>Unable to verify this selection</h2>
    }
    return <section className="osp-card">
      <h2>Check the selection</h2>
      <p>Choose a service with one visible release binding in {context.environment}.</p>
    </section>
  }
  if (view === 'architecture') return <ArchitectureView {...props} />
  if (!data.binding.release) {
    return <section className="osp-card">
      <h2>No bound release verified</h2>
      <p>Check the release binding in {context.environment} before investigating runtime resources.</p>
    </section>
  }
  // A current admission denial takes precedence over any resource failure.
  // Its next check is already actionable while the runtime evidence loads.
  const denied = view === 'diagnostics' && data.binding.conditions.some(condition => condition.denial)
  if (!denied && data.pending?.some(source => source === 'tree' || source === 'rollout')) {
    return <section className="osp-card osp-stack">
      <h2>Checking evidence for {context.component}</h2>
      <ReleaseLink {...props} />
    </section>
  }
  return view === 'canary' ? <CanaryView {...props} /> : <DiagnosticsView {...props} />
}

export function OperationsView({ context, view, host }: PortalProps) {
  const { namespace, project, component, environment } = context
  const [attempt, setAttempt] = useState(0)
  const request = useMemo(() => ({
    context: { namespace, project, component, environment }, view, host, attempt,
  }), [namespace, project, component, environment, view, host, attempt])
  const [reply, setReply] = useState<{ request: PortalProps, data: Investigation }>()
  const refreshed = useRef(false)
  const region = useRef<HTMLDivElement>(null)

  useEffect(() => {
    const controller = new AbortController()
    setReply(undefined)
    function publish(data?: Investigation) {
      if (data && !controller.signal.aborted) setReply({ request, data })
    }
    investigate(request, controller.signal, undefined, publish).then(publish)
    return () => controller.abort()
  }, [request])

  // Hide old details during render, even before the previous effect is cleaned up.
  const data = reply?.request === request ? reply.data : undefined
  useEffect(() => {
    if (data && refreshed.current) {
      if (document.activeElement === document.body) region.current?.focus()
      refreshed.current = false
    }
  }, [data])

  if (!validSelection(context)) return <p role="status">Choose a service, project and environment to investigate.</p>
  if (!data) return <p role="status">Checking evidence for {component} in {environment}…</p>

  return <div className="osp-operations osp-stack" ref={region} tabIndex={-1}>
    <InvestigationView {...request} data={data} />
    <Sources data={data} retry={() => {
      refreshed.current = true
      setAttempt(value => value + 1)
    }} />
  </div>
}
