import { useEffect, useMemo, useRef, useState } from 'react'
import { ArchitectureView } from './ArchitectureView'
import { CanaryView } from './CanaryView'
import type { PortalProps } from '../contract'
import { DiagnosticsView } from './DiagnosticsView'
import { Sources } from './evidence'
import { investigate, validSelection } from './read'
import type { Investigation } from './read'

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

  return <div className="osp-operations osp-stack" ref={region} tabIndex={-1}
    style={{ overflowWrap: 'anywhere', minWidth: 0 }}>
    {!data.binding ? <section className="osp-card">
      <h2>Check the selection</h2>
      <p>Choose a service with one visible release binding in {environment}.</p>
    </section> : view === 'canary' ? <CanaryView {...request} data={data} />
      : view === 'architecture' ? <ArchitectureView {...request} data={data} />
      : <DiagnosticsView {...request} data={data} />}
    <Sources data={data} retry={() => {
      refreshed.current = true
      setAttempt(value => value + 1)
    }} />
  </div>
}
