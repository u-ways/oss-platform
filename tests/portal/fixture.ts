import type { PortalContext, PortalHost, PortalResult, PortalSource } from '../../platform/portal/contract'
import { sameScope } from '../../platform/portal/registry'

export type FixtureRow = {
  source: PortalSource
  scope: PortalContext
  result: PortalResult
  delayMs?: number
}

// A missing fixture is unavailable, never a successful empty observation.
export function fixtureHost(rows: readonly FixtureRow[], href: PortalHost['href'] = () => undefined): PortalHost {
  return {
    href,
    async read(source, scope, signal) {
      signal.throwIfAborted()
      const matches = rows.filter(row => row.source === source && sameScope(row.scope, scope))
      if (matches.length !== 1) return { state: 'unavailable' }
      const row = matches[0]
      if (row.delayMs) {
        await new Promise<void>((resolve, reject) => {
          const abort = () => {
            clearTimeout(timer)
            reject(signal.reason)
          }
          const timer = setTimeout(() => {
            signal.removeEventListener('abort', abort)
            resolve()
          }, row.delayMs)
          signal.addEventListener('abort', abort, { once: true })
        })
      }
      signal.throwIfAborted()
      return structuredClone(row.result)
    },
  }
}
