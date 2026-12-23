// Synthetic data and optional test views live solely in the test bundle.
import { createRoot } from 'react-dom/client'
import { useEffect, useState } from 'react'
import type { Connection } from '../../platform/portal/access'
import { kinds } from '../../platform/portal/catalogue'
import type { PortalProps } from '../../platform/portal/contract'
import { register } from '../../platform/portal/registry'
import { Home } from '../../platform/portal/home'
import { registry as installed } from '../../platform/portal/available'
import { Setup } from '../../platform/portal/setup'
import { GroupOverview, Teams } from '../../platform/portal/teams'
import { Session } from '../../platform/portal/session'
import { Receipts } from '../../platform/portal/receipts'
import { Work, type Permissions } from '../../platform/portal/work'
import { boundRelease, boundTree, exampleComponent, flatBinding, partner, rawList, scope } from './example'
import { clients, receiptComponent, receiptPath, receiptRows, receiptWorkload, selectedClient } from './receipts'

export type Scenario = {
  modules?: 'both' | 'services' | 'operations' | 'none' | 'installed'
  deny?: string
  unavailable?: string
  omit?: string
  delay?: number
  deniedServices?: number
  stars?: string[]
  saveError?: boolean
  receipts?: string
}
declare global {
  interface Window {
    scenario: Scenario
    changeUser(user: string): void
    replaceConnection(user: string): void
    visit(to: string): void
    requests: string[]
  }
}

let account = 'developer'
const listeners = new Set<() => void>()
window.requests = []
window.changeUser = user => {
  account = user
  listeners.forEach(notify => notify())
}
function subscribe(notify: () => void) {
  listeners.add(notify)
  return () => { listeners.delete(notify) }
}

let connection: Connection = {
  origin: location.origin,
  identity: async () => account,
  discover: async plugin => `/api/${plugin}`,
  async fetch(url, options) {
    const { pathname, searchParams } = new URL(url)
    const kind = kinds.find(key => searchParams.get('filter') === `kind=${key}`)
    const request = kind ?? pathname.split('/').at(-1)
    const { deny, unavailable, omit, delay, receipts } = window.scenario
    const contract = account === 'developer' && receipts
    const visible = account === 'developer' ? [scope, partner] : [partner]
    window.requests.push(url)
    if (request === deny) return new Response(null, { status: 403 })
    if (request === unavailable) return new Response(null, { status: 503 })
    if (pathname === '/api/user-settings/buckets/default.starredEntities/keys/entityRefs' && options.method === 'PUT') {
      if (window.scenario.saveError) return new Response(null, { status: 403 })
      const refs = JSON.parse(String(options.body)).value
      localStorage.setItem('fixture.stars.' + account, JSON.stringify(refs))
      return Response.json({ value: refs })
    }
    if (pathname === '/api/catalog/osp/receipts/try') {
      if (delay) await new Promise(resolve => setTimeout(resolve, delay))
      return Response.json({ ...JSON.parse(String(options.body)), environment: 'development', status: 'processed', sequence: 17 })
    }
    if (request === 'multiget') {
      const value = window.scenario.stars ?? JSON.parse(localStorage.getItem('fixture.stars.' + account) ?? '[]')
      return Response.json({ items: [{ value }] })
    }
    if (request === 'evaluate-with-context') {
      const { environment, resourceRef } = JSON.parse(String(options.body))
      const known = [...visible, ...(contract ? clients : [])].some(item => resourceRef === `component:${item.namespace}/${item.component}`)
      return Response.json({ allowed: known && environment !== deny })
    }
    if (pathname === '/api/catalog/entities/by-query' && !kind) {
      const items = contract && searchParams.get('filter') === 'kind=api,metadata.namespace=team-payments,metadata.name=payment-receipts'
        ? receiptRows('api', contract) : []
      if (delay) await new Promise(resolve => setTimeout(resolve, delay))
      return Response.json({ items, pageInfo: {} })
    }
    if (kind) {
      const hidden = omit === kind || omit === 'services' && (kind === 'component' || kind === 'api')
      const items = visible.flatMap(selected => hidden && selected === scope ? [] : rawList(kind, selected))
      if (contract && !hidden) items.push(...receiptRows(kind, contract, omit))
      if (kind === 'component') {
        for (let i = 0; i < (window.scenario.deniedServices ?? 0); i++) {
          items.push(...rawList(kind, { ...scope, component: `denied-${i}` }))
        }
      }
      return Response.json({ items, pageInfo: {} })
    }
    const client = contract ? selectedClient(searchParams) : undefined
    if (client && client.component === deny) return new Response(null, { status: 403 })
    const selected = client ?? visible.find(item => item.namespace === searchParams.get('namespaceName'))
    if (!selected) return new Response(null, { status: 403 })
    if (selected === scope && delay) await new Promise(resolve => setTimeout(resolve, delay))
    if (request === 'definition') return searchParams.get('resourceName')?.startsWith('denied-')
      ? new Response(null, { status: 403 })
      : Response.json({ success: true, data: client ? receiptComponent(client) : exampleComponent(selected) })
    if (client && request === 'workload') return Response.json(receiptWorkload(client))
    if (request === 'release-bindings') {
      const items = client || omit === 'release-bindings' ? [] : [flatBinding(selected)]
      return Response.json({ success: true, data: { items } })
    }
    if (request === 'component-release') return Response.json({ success: true,
      data: boundRelease(selected, searchParams.get('releaseName')!) })
    if (request === 'resourcetree') return Response.json(boundTree(selected, searchParams.get('releaseBindingName')!))
    if (request === 'resource-events') return Response.json({ events: [] })
    throw new Error('unexpected fixture read')
  },
}

function ExampleView({ context, view, host }: PortalProps) {
  const [result, setResult] = useState('loading')
  useEffect(() => {
    const controller = new AbortController()
    host.read('component', context, controller.signal).then(value => setResult(value.state)).catch(() => {})
    return () => controller.abort()
  }, [context, host])
  return <section className="osp-card">
    <h2>{view === 'diagnostics' ? 'Investigate this release' : 'Release details'}</h2>
    <p role="status">{context.namespace} · {context.environment} · {result}</p>
  </section>
}

const enabled = window.scenario.modules ?? 'both'
const registry = enabled === 'installed' ? installed : register(
  enabled === 'both' || enabled === 'services' ? ExampleView : undefined,
  enabled === 'both' || enabled === 'operations' ? ExampleView : undefined,
)
const Permissions: Permissions = ({ children }) => <>{children({ logs: true })}</>
const root = createRoot(document.getElementById('root')!)
function render() {
  const team = location.pathname.match(/^\/catalog\/default\/group\/(team-[a-z0-9-]+)$/)
  root.render(<Session connection={connection} location={location.pathname + location.search}
    navigate={window.visit} registry={registry} subscribe={subscribe}>
    {data => location.pathname === '/' ? <Home {...data} />
      : location.pathname === '/start-service' ? <Setup {...data} search={location.search} />
      : location.pathname === '/teams' ? <Teams {...data} />
      : location.pathname === receiptPath ? <Receipts {...data} mode="message" />
      : location.pathname === receiptPath + '/try-out' ? <Receipts {...data} mode="try-out" />
      : location.pathname === receiptPath + '/definition' ? <Receipts {...data} mode="definition" />
      : team ? <GroupOverview {...data} teamRef={`group:default/${team[1]}`} />
      : <Work {...data} search={location.search} navigate={window.visit} Permissions={Permissions} />}
  </Session>)
}
window.visit = to => {
  history.pushState(null, '', to)
  render()
}
window.replaceConnection = user => {
  account = user
  connection = { ...connection }
  render()
}
window.addEventListener('popstate', render)
render()
