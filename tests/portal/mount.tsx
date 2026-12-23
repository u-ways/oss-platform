import { createRoot } from 'react-dom/client'
import { flushSync } from 'react-dom'
import { registry } from '../../platform/portal/available'
import { fixtureHost } from './fixture'
import type { MountOptions } from './browser'

declare global {
  interface Window {
    mountView(options: MountOptions): void
  }
}

const root = createRoot(document.getElementById('root')!)
window.mountView = ({ view, context, rows, links, theme }) => {
  const View = registry[view]
  const host = fixtureHost(rows, target => links?.[target])
  document.body.dataset.themeMode = theme ?? 'light'
  flushSync(() => root.render(
    <main className="osp-portal">
      {View ? <View context={context} view={view} host={host} /> : <p>View unavailable</p>}
    </main>,
  ))
}
