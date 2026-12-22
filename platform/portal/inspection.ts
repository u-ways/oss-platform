import { useEffect, useState } from 'react'
import { failure, type Reading } from './access'
import { bindings, permitted, releaseAccess, type Binding, type ReleaseAccess } from './bindings'
import type { Entry } from './catalogue'
import { readComponent } from './host'
import { scopeOf } from './routes'
import type { PageData } from './session'

export type Service = {
  item: Entry
  access: ReleaseAccess
  deployments: Reading<Binding[]>
}

export function firstEnvironment(service: Service) {
  const allowed = permitted(service.access)
  const bindings = service.deployments.state === 'ready' ? service.deployments.data : []
  return allowed.find(name => bindings.some(row => row.environment === name && row.releaseName)) ?? allowed[0]
}

// Catalogue access and component access can change separately. Verify each
// component before using its name, saved reference, endpoint or deployment.
export function useServices({ read, directory }: PageData, choices: Entry[], includeDeployments = false) {
  const [results, setResults] = useState<Map<string, Reading<Service>>>(new Map())
  const { environment } = directory
  // Reordering the same selection (for example by starring a service) does
  // not invalidate verified replies. A Session remount clears the whole map.
  const selection = choices.map(item => item.ref).sort().join(',')
  useEffect(() => {
    if (!choices.length || environment.state === 'loading') return undefined
    const controller = new AbortController()
    const { signal } = controller
    const queue = choices.filter(item => {
      const previous = results.get(item.ref)
      return !previous || includeDeployments && previous.state === 'ready' && previous.data.deployments.state === 'loading'
    })
    const publish = (item: Entry, result: Reading<Service>) => {
      if (!signal.aborted) setResults(previous => new Map(previous).set(item.ref, result))
    }
    async function inspect(item: Entry) {
      const scope = scopeOf(item, '')
      try {
        await readComponent(read, scope, signal)
        const access = await releaseAccess(read, directory, item, signal)
        const observedAt = new Date().toISOString()
        const data: Service = { item, access, deployments: { state: 'loading' } }
        publish(item, { state: 'ready', data, observedAt })
        if (includeDeployments) {
          let deployments: Reading<Binding[]>
          try {
            const rows = await bindings(read, scope, access, signal)
            deployments = rows.length ? { state: 'ready', data: rows, observedAt: new Date().toISOString() } : { state: 'empty' }
          } catch (error) {
            deployments = failure(error)
          }
          publish(item, { state: 'ready', data: { ...data, deployments }, observedAt })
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
  }, [read, selection, environment, includeDeployments])
  const rows = choices.map(item => results.get(item.ref))
  const services = rows.flatMap(row => row?.state === 'ready' ? [row.data] : [])
  return {
    services, loading: rows.some(row => !row),
    denied: rows.some(row => row?.state === 'denied'),
    unavailable: rows.some(row => row?.state === 'unavailable'),
  }
}
