import { useEffect, useMemo, useState } from 'react'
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

  useEffect(() => {
    const controller = new AbortController()
    investigate(request, controller.signal).then(data => {
      if (data && !controller.signal.aborted) setReply({ request, data })
    })
    return () => controller.abort()
  }, [request])

  // Hide old details during render, even before the previous effect is cleaned up.
  const data = reply?.request === request ? reply.data : undefined
  if (!validSelection(context)) return <p role="status">Choose a service, project and environment to investigate.</p>
  if (!data) return <p role="status">Checking evidence for {component} in {environment}…</p>

  return <div className="osp-operations osp-stack" style={{ overflowWrap: 'anywhere', minWidth: 0 }}>
    {!data.binding ? <section className="osp-card">
      <h2>Check the selection</h2>
      <p>Choose a service with one visible release binding in {environment}.</p>
    </section> : view === 'canary' ? <CanaryView {...request} data={data} />
      : view === 'diagnostics' && <DiagnosticsView {...request} data={data} />}
    <Sources data={data} retry={() => setAttempt(value => value + 1)} />
  </div>
}
