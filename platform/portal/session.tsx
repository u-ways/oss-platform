import { useCallback, useEffect, useMemo, useState, type MouseEvent, type ReactNode } from 'react'
import { connect, type Connection, type Read, type Reading } from './access'
import { kinds, listing, type Directory } from './catalogue'
import { usePreferences, type Preferences } from './personal'
import type { Registry } from './registry'

export type PageData = {
  account: string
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
  const retry = useCallback(() => setVersion(value => value + 1), [])
  useEffect(() => {
    const unsubscribe = props.subscribe(retry)
    const restore = (event: PageTransitionEvent) => { if (event.persisted) retry() }
    const recheck = () => { if (document.visibilityState === 'visible') retry() }
    window.addEventListener('pageshow', restore)
    document.addEventListener('visibilitychange', recheck)
    return () => {
      window.removeEventListener('pageshow', restore)
      document.removeEventListener('visibilitychange', recheck)
      unsubscribe()
    }
  }, [props.subscribe, retry])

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
    <Account key={`${version}:${props.location}`} {...props} retry={retry} />
  </div>
}

function Account(props: SessionProps & { retry(): void }) {
  const { connection, retry } = props
  const [resolved, setResolved] = useState<{ account: string, connection: Connection }>()
  useEffect(() => {
    let current = true
    connection.identity().catch(() => '').then(account => { if (current) setResolved({ account, connection }) })
    return () => { current = false }
  }, [connection])
  const account = resolved?.connection === connection ? resolved.account : undefined
  if (!account) return <Status result={{ state: account === '' ? 'denied' : 'loading' }} name="your session" retry={retry} />
  return <SignedIn key={account} {...props} account={account} />
}

function SignedIn({ connection, retry, children, registry, account }: SessionProps & { retry(): void, account: string }) {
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
    {children({ read, registry, directory, retry, account, preferences })}
  </>
}
