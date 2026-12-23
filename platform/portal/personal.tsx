import { useCallback, useEffect, useRef, useState } from 'react'
import { failure, fields, identifier, ReadError, saveStars, type Connection, type Read, type Reading } from './access'
import { teamName, type Entry } from './catalogue'
import type { PortalContext } from './contract'
import { sameScope } from './registry'

export type Saved = { team?: string, recent: PortalContext[] }

// Never spread data from storage into a URL or write a previous response back.
export function restore(value: unknown): Saved {
  const { team, recent } = fields(value)
  const result: Saved = { recent: [] }
  if (typeof team === 'string' && team.startsWith('group:default/team-') && teamName(team.slice('group:default/team-'.length))) {
    result.team = team
  }
  for (const item of Array.isArray(recent) ? recent.slice(0, 5) : []) {
    const { namespace, project, component, environment } = fields(item)
    if (identifier(namespace) && identifier(project) && identifier(component) && identifier(environment)) {
      const scope = { namespace, project, component, environment }
      if (!result.recent.some(other => sameScope(scope, other))) result.recent.push(scope)
    }
  }
  return result
}

function useVisits(account: string) {
  const [key, setKey] = useState<string>()
  const [saved, setSaved] = useState<Saved>({ recent: [] })
  const [historyError, setHistoryError] = useState(false)
  useEffect(() => {
    if (!account) return undefined
    let active = true
    async function load() {
      const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(account))
      const name = 'osp.visits.' + Array.from(new Uint8Array(digest), item => item.toString(16).padStart(2, '0')).join('')
      if (!active) return
      setKey(name)
      const raw = localStorage.getItem(name)
      if (raw && raw.length <= 4096) setSaved(restore(JSON.parse(raw)))
    }
    load().catch(() => { if (active) setHistoryError(true) })
    return () => { active = false }
  }, [account])

  const update = useCallback((change: (previous: Saved) => Saved) => {
    if (!key) return
    try {
      const raw = localStorage.getItem(key)
      let previous: Saved = { recent: [] }
      if (raw && raw.length <= 4096) {
        try { previous = restore(JSON.parse(raw)) } catch { /* Discard damaged storage. */ }
      }
      const next = restore(change(previous))
      if (next.team || next.recent.length) localStorage.setItem(key, JSON.stringify(next))
      else localStorage.removeItem(key)
      setSaved(next)
      setHistoryError(false)
    } catch {
      setHistoryError(true)
    }
  }, [key])
  const visit = useCallback((scope: PortalContext) => update(previous => ({
    team: previous.team, recent: [scope, ...previous.recent.filter(item => !sameScope(item, scope))],
  })), [update])
  const remember = useCallback((team?: string) => update(previous => ({ ...previous, team })), [update])
  const clear = useCallback(() => update(() => ({ recent: [] })), [update])
  return { saved, visit, remember, clear, historyError }
}

// Read the existing Backstage star bucket directly. The singleton star observable
// can immediately replay the previous account's set before settings refresh.
export async function stars(read: Read, signal: AbortSignal) {
  const { items } = fields(await read('multiget', {}, signal))
  if (!Array.isArray(items) || items.length !== 1) throw new ReadError()
  const refs: unknown = items[0] === null ? [] : fields(items[0]).value
  if (!Array.isArray(refs) || !refs.every(ref => typeof ref === 'string')) throw new ReadError()
  return new Set<string>(refs)
}

// Both the native catalogue control and the shell write the same account's
// Backstage bucket. Serialise read-modify-write requests and never replay a
// cached set across accounts or overwrite an unrelated template favourite.
let pendingWrite = Promise.resolve()
export const starUpdates = new EventTarget()

export function changeStar(connection: Connection, account: string, read: Read, signal: AbortSignal,
                           ref: string, selected?: boolean) {
  const write = pendingWrite.then(async () => {
    signal.throwIfAborted()
    const refs = await stars(read, signal)
    const add = selected ?? !refs.has(ref)
    if (add) refs.add(ref)
    else refs.delete(ref)
    await saveStars(connection, account, [...refs], signal)
    const data = await stars(read, signal)
    if (data.has(ref) !== add) throw new ReadError()
    signal.throwIfAborted()
    starUpdates.dispatchEvent(new Event('change'))
    return data
  })
  pendingWrite = write.then(() => {}, () => {})
  return write
}

export function usePreferences(account: string, connection: Connection, read: Read) {
  const visits = useVisits(account)
  const [favourites, setFavourites] = useState<Reading<Set<string>>>({ state: 'loading' })
  const [pending, setPending] = useState(false)
  const [saveError, setSaveError] = useState(false)
  const active = useRef<AbortController>()
  useEffect(() => {
    if (!account) return undefined
    const controller = new AbortController()
    active.current = controller
    stars(read, controller.signal).then(data => {
      if (!controller.signal.aborted) setFavourites({ state: 'ready', data, observedAt: new Date().toISOString() })
    }).catch(error => {
      if (!controller.signal.aborted) setFavourites(failure(error))
    })
    return () => controller.abort()
  }, [account, read])

  async function toggle(service: Entry) {
    const signal = active.current?.signal
    if (!signal || pending || service.kind !== 'component' || favourites.state !== 'ready') return
    const remove = favourites.data.has(service.ref)
    setPending(true)
    setSaveError(false)
    try {
      const data = await changeStar(connection, account, read, signal, service.ref, !remove)
      if (!signal.aborted) setFavourites({ state: 'ready', data, observedAt: new Date().toISOString() })
    } catch {
      if (!signal.aborted) setSaveError(true)
    } finally {
      if (!signal.aborted) setPending(false)
    }
  }
  return { ...visits, favourites, toggle, pending, saveError }
}

export type Preferences = ReturnType<typeof usePreferences>

export function Favourite({ service, preferences }: { service: Entry, preferences: Preferences }) {
  const { favourites, pending, toggle } = preferences
  if (favourites.state !== 'ready') return null
  const selected = favourites.data.has(service.ref)
  const action = selected ? `Remove ${service.name} from favourites` : `Add ${service.name} to favourites`
  return <button type="button" className="osp-button osp-star" title={action}
    aria-label={`${action} in ${service.namespace} / ${service.project}`}
    aria-pressed={selected} disabled={pending} onClick={() => toggle(service)}>
    <svg aria-hidden="true" width="20" height="20" viewBox="0 0 24 24" stroke="currentColor"
      fill={selected ? 'currentColor' : 'none'} strokeWidth="1.8" strokeLinejoin="round">
      <path d="m12 2 3 6.4 7 .9-5.1 4.9 1.3 7-6.2-3.4-6.2 3.4 1.3-7L2 9.3l7-.9Z" />
    </svg>
  </button>
}
