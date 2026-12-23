import { useEffect, useState } from 'react'
import { failure, type Reading } from './access'
import { bindings, permitted, releaseAccess, type Binding, type ReleaseAccess } from './bindings'
import type { Entry } from './catalogue'
import { readComponent } from './host'
import { sourceFile } from './monorepo'
import { scopeOf } from './routes'
import type { Saved } from './personal'
import type { PageData } from './session'

export type Service = {
  item: Entry
  source?: string
  access: ReleaseAccess
  deployments: Reading<Binding[]>
}

function recentFor(item: Entry, saved: Saved) {
  return saved.recent.filter(scope => scope.namespace === item.namespace &&
    scope.project === item.project && scope.component === item.name)
}

export function firstEnvironment(service: Service, saved: Saved) {
  const allowed = permitted(service.access)
  const recent = recentFor(service.item, saved)
  if (service.deployments.state === 'denied' || service.deployments.state === 'unavailable') return undefined
  if (service.deployments.state === 'loading') return recent.length ? undefined : allowed[0]
  const last = recent.find(scope => allowed.includes(scope.environment))
  if (last) return last.environment
  const bindings = service.deployments.state === 'ready' ? service.deployments.data : []
  return allowed.find(name => bindings.some(row => row.environment === name && row.releaseName)) ?? allowed[0]
}

// Catalogue access and component access can change separately. Verify each
// component before using its name, saved reference, endpoint or deployment.
export function useServices({ read, directory, preferences }: PageData, choices: Entry[],
                            include: 'all' | 'recent' | 'none' = 'none') {
  const [results, setResults] = useState<Map<string, Reading<Service>>>(new Map())
  const { environment } = directory
  // Reordering the same selection (for example by starring a service) does
  // not invalidate verified replies. A Session remount clears the whole map.
  const needsBindings = (item: Entry) => include === 'all' ||
    include === 'recent' && recentFor(item, preferences.saved).length > 0
  const selection = choices.map(item => item.ref + (needsBindings(item) ? '+' : '')).sort().join(',')
  useEffect(() => {
    if (!choices.length || environment.state === 'loading') return undefined
    const controller = new AbortController()
    const { signal } = controller
    const queue = choices.filter(item => {
      const previous = results.get(item.ref)
      return !previous || needsBindings(item) && previous.state === 'ready' && previous.data.deployments.state === 'loading'
    })
    const publish = (item: Entry, result: Reading<Service>) => {
      if (!signal.aborted) setResults(previous => new Map(previous).set(item.ref, result))
    }
    async function inspect(item: Entry) {
      const scope = scopeOf(item, '')
      try {
        const { annotations } = (await readComponent(read, scope, signal)).metadata
        const source = sourceFile(annotations['github.com/project-slug'],
          annotations['backstage.io/source-location'], item.repository)?.href
        const access = await releaseAccess(read, directory, item, signal)
        const observedAt = new Date().toISOString()
        const data: Service = { item, source, access, deployments: { state: 'loading' } }
        if (needsBindings(item)) {
          if (include === 'all') publish(item, { state: 'ready', data, observedAt })
          let deployments: Reading<Binding[]>
          try {
            const rows = await bindings(read, scope, access, signal)
            deployments = rows.length ? { state: 'ready', data: rows, observedAt: new Date().toISOString() } : { state: 'empty' }
          } catch (error) {
            deployments = failure(error)
          }
          publish(item, { state: 'ready', data: { ...data, deployments }, observedAt })
        } else {
          publish(item, { state: 'ready', data, observedAt })
        }
      } catch (error) {
        publish(item, failure(error))
      }
    }
    async function next() {
      while (!signal.aborted && queue.length) await inspect(queue.shift()!)
    }
    for (let i = 0; i < 3; i++) void next()
    return () => controller.abort()
  }, [read, selection, environment, include])
  const rows = choices.map(item => results.get(item.ref))
  const services = rows.flatMap(row => row?.state === 'ready' ? [row.data] : [])
  return {
    services, loading: rows.some(row => !row),
    denied: rows.some(row => row?.state === 'denied'),
    unavailable: rows.some(row => row?.state === 'unavailable'),
  }
}
