import { useCallback, useEffect, useMemo, useState, type MouseEvent, type ReactNode } from 'react'
import { bounded, connect, type Connection, type Read, type Reading } from './access'
import { kinds, listing, type Directory } from './catalogue'
import { usePreferences, type Preferences } from './personal'
import type { Registry } from './registry'

type Draft = { preview?: { account: string, team: string, name: string } }

export type PageData = {
  account: string
  draft: Draft
  read: Read
  directory: Directory
  registry: Registry
  preferences: Preferences
  retry(): void
}

export function Observed({ at }: { at: string }) {
  return <time dateTime={at} title={at}>{new Date(at).toLocaleString('en-GB', {
    day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit',
  })}</time>
}

export function Status({ result, name, retry, children }: {
  result: Reading<unknown>, name: string, retry: () => void, children?: ReactNode
}) {
  switch (result.state) {
    case 'ready': return null
    case 'empty': return <div className="osp-muted">{children ?? `No ${name} to show.`}</div>
    case 'loading': return <p role="status" className="osp-muted">Loading {name}…</p>
    default:
      return <div className="osp-row">
        <p role="status">
          {result.state === 'stale' ? <>Stale {name}. Last observed <Observed at={result.observedAt} />.</>
            : result.state === 'denied' ? <>Access denied for {name}. Check your team access.</>
            : <>Unable to load {name}. The source is unavailable.</>}
        </p>
        <button type="button" className="osp-button" onClick={retry}>Try again</button>
      </div>
  }
}

type SessionProps = {
  connection: Connection
  registry: Registry
  location: string
  navigate(to: string): void
  subscribe(listener: () => void): () => void
  children(data: PageData): ReactNode
}

// Key the whole subtree, including independent requests and feature component state.
// A change of scope must clear the previous render before waiting for any new read.
export function Session(props: SessionProps) {
  const [version, setVersion] = useState(0)
  // Keep only valid setup input across a same-page access check, for example
  // when the developer switches back from the guide. Never persist a draft.
  const draft = useMemo<Draft>(() => ({}), [props.connection, props.location])
  const retry = useCallback(() => setVersion(value => value + 1), [])
  useEffect(() => {
    const unsubscribe = props.subscribe(() => {
      delete draft.preview
      retry()
    })
    const restore = (event: PageTransitionEvent) => { if (event.persisted) retry() }
    const recheck = () => { if (document.visibilityState === 'visible') retry() }
    window.addEventListener('pageshow', restore)
    document.addEventListener('visibilitychange', recheck)
    return () => {
      window.removeEventListener('pageshow', restore)
      document.removeEventListener('visibilitychange', recheck)
      unsubscribe()
    }
  }, [props.subscribe, retry, draft])

  // Preserve native anchor behaviour for keyboard use, modified clicks and new tabs.
  function follow(event: MouseEvent<HTMLDivElement>) {
    if (event.defaultPrevented || event.button !== 0 || event.ctrlKey || event.shiftKey || event.altKey || event.metaKey) return
    const link = event.target instanceof Element && event.target.closest('a')
    if (!link || link.target || link.hasAttribute('download') || !link.getAttribute('href')?.startsWith('/') ||
        link.origin !== window.location.origin) return
    event.preventDefault()
    props.navigate(link.pathname + link.search + link.hash)
  }

  return <div className="osp-portal" onClick={follow}>
    <Account key={`${version}:${props.location}`} {...props} draft={draft} retry={retry} />
  </div>
}

type ActiveSession = SessionProps & { draft: Draft, retry(): void }

function Account(props: ActiveSession) {
  const { connection, retry } = props
  const [resolved, setResolved] = useState<{ account?: string, connection: Connection }>()
  useEffect(() => {
    const controller = new AbortController()
    const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(12000)])
    bounded(connection.identity(), signal).catch(() => undefined).then(account => {
      if (!controller.signal.aborted) setResolved({ account, connection })
    })
    return () => controller.abort()
  }, [connection])
  const active = resolved?.connection === connection
  const account = active && resolved.account
  if (!account) return <Status result={{ state: !active ? 'loading' : account === '' ? 'denied' : 'unavailable' }}
    name="your session" retry={retry} />
  return <SignedIn key={account} {...props} account={account} />
}

function SignedIn({ connection, retry, children, registry, account, draft }: ActiveSession & { account: string }) {
  const read = useMemo(() => connect(connection, account, retry), [connection, account, retry])
  const [directory, setDirectory] = useState<Directory>({
    group: { state: 'loading' }, system: { state: 'loading' }, component: { state: 'loading' },
    api: { state: 'loading' }, environment: { state: 'loading' },
  })
  useEffect(() => {
    const controller = new AbortController()
    for (const kind of kinds) {
      listing(read, kind, controller.signal).then(result => {
        if (!controller.signal.aborted) setDirectory(previous => ({ ...previous, [kind]: result }))
      }).catch(() => { /* Only an aborted read rejects. */ })
    }
    return () => controller.abort()
  }, [account, read])
  const preferences = usePreferences(account, connection, read)
  return <>
    {preferences.saveError && <p className="osp-alert" role="alert">Could not save your favourites. Try again.</p>}
    {preferences.historyError && <p className="osp-alert" role="alert">Visit history is unavailable. Check browser storage.</p>}
    {children({ read, registry, directory, retry, account, preferences, draft })}
  </>
}
