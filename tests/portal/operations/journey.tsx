// A minimal release link for the offline round trip. The actual service view
// and native signed-in adapters belong to the integrated portal.
import { createRoot } from 'react-dom/client'
import type { PortalContext, PortalHost, PortalSource } from '../../../platform/portal/contract'
import { registry } from '../../../platform/portal/available'
import { fixtureHost } from '../fixture'
import { architectureTree, owned, workload } from './architecture'
import { ready, responses, scope } from './fixtures'
import { pausedTree } from './production'

declare global {
  interface Window {
    operationReads: { source: PortalSource, selection: PortalContext }[]
  }
}

function path(view: string, selection: PortalContext) {
  return '/' + view + '?' + new URLSearchParams(selection)
}

function journey() {
  const query = new URLSearchParams(location.search)
  const selection = {
    namespace: query.get('namespace') ?? '', project: query.get('project') ?? '',
    component: query.get('component') ?? '', environment: query.get('environment') ?? '',
  }
  const page = location.pathname.slice(1)
  const data = responses({
    component: ready(owned), workload: ready(workload),
    tree: ready(page === 'architecture' ? architectureTree() : pausedTree()),
  })
  const fixture = fixtureHost((Object.keys(data) as PortalSource[]).map(source =>
    ({ source, scope, result: data[source]! })))
  window.operationReads = []
  const host: PortalHost = {
    href: path,
    read(source, context, signal) {
      window.operationReads.push({ source, selection: { ...context } })
      return fixture.read(source, context, signal)
    },
  }
  if (page === 'service') return <a href={path('diagnostics', selection)}>Investigate this release</a>
  if (page !== 'diagnostics' && page !== 'canary' && page !== 'architecture') return null
  const View = registry[page]
  return View && <View view={page} context={selection} host={host} />
}

document.addEventListener('DOMContentLoaded', () => {
  createRoot(document.getElementById('root')!).render(<main className="osp-portal">{journey()}</main>)
})
