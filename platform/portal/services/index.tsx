import { useEffect, useMemo, useState } from 'react'
import type { PortalProps } from '../contract'
import { ApiExplorer, apiDetails } from './api'
import { Compare, comparison } from './compare'
import { History, history } from './history'
import { Overview, overview } from './overview'
import { limitation } from './presentation'
import { component, fields, reader } from './source'
import { serviceStyles } from './styles'

export async function loadService({ host, context, view }: PortalProps, signal: AbortSignal) {
  const read = reader(host, context, signal)
  const selected = await read('component', data => component(fields(data), context))
  if (!selected.data) return { view: 'limited' as const, component: selected }

  switch (view) {
    case 'service':
      return { view, component: selected, data: await overview(read, context, selected.data) } as const
    case 'compare':
      return { view, context, data: await comparison(host, context, signal) } as const
    case 'api':
      return { view, data: await apiDetails(read, context, selected) } as const
    case 'history':
      return { view, data: await history(read, context, selected.data) } as const
    default:
      return { view: 'unsupported' as const }
  }
}

type Page = Awaited<ReturnType<typeof loadService>>

export function ServiceContent({ page, host }: { page: Page, host: PortalProps['host'] }) {
  switch (page.view) {
    case 'limited':
      return (
        <section className="osp-card" role="status">
          <h2>Service · {limitation(page.component)}</h2>
          <p>{page.component.state === 'denied'
            ? 'Your account cannot read this service. Choose a service you have access to.'
            : 'Check the selected project and service or try again.'}</p>
        </section>
      )
    case 'service':
      return <Overview host={host} component={page.component} data={page.data} />
    case 'compare':
      return <Compare host={host} context={page.context} data={page.data} />
    case 'api':
      return <ApiExplorer host={host} data={page.data} />
    case 'history':
      return <History host={host} data={page.data} />
    default:
      return null
  }
}

export function ServiceView({ host, view, context }: PortalProps) {
  const { namespace, project, component, environment } = context
  const [attempt, setAttempt] = useState(0)
  const request = useMemo(() => ({
    host, view, context: { namespace, project, component, environment }, attempt,
  }), [host, view, namespace, project, component, environment, attempt])
  const [response, setResponse] = useState<{ request: PortalProps, page: Page }>()

  useEffect(() => {
    const controller = new AbortController()
    setResponse(undefined)
    loadService(request, controller.signal).then(page => {
      if (!controller.signal.aborted) setResponse({ request, page })
    })
    return () => controller.abort()
  }, [request])

  // A new host means a new caller. Hide the old page during render, before
  // effect cleanup, even when two teams have a component with the same name.
  const page = request === response?.request ? response.page : undefined
  return (
    <div className="osp-services osp-stack">
      <style>{serviceStyles}</style>
      {page ? <ServiceContent host={host} page={page} /> : <p role="status">Loading service…</p>}
      <div className="osp-row">
        <button type="button" className="osp-button" disabled={!page} onClick={() => setAttempt(value => value + 1)}>
          Refresh service
        </button>
      </div>
    </div>
  )
}
