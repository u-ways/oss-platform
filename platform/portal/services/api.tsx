import { useMemo, useRef, useState } from 'react'
import type { PortalContext, PortalHost } from '../contract'
import { deployment } from './deployment'
import { endpoints } from './endpoints'
import { example, observedRoute } from './examples'
import { definition } from './openapi'
import type { Operation } from './openapi'
import { Actions, Sources, limitation } from './presentation'
import { fields, hasOwner } from './source'
import type { Reader, Reading } from './source'

export async function apiDetails(read: Reader, context: PortalContext, component: Reading<unknown>) {
  const [selected, registered] = await Promise.all([
    deployment(read, context, false),
    read('workload', value => {
      const data = fields(value)
      const spec = fields(data.spec)
      if (fields(data.metadata).namespace !== context.namespace || !hasOwner(spec, context)) return
      return endpoints(spec.endpoints)
    }),
  ])
  const { binding, release } = selected
  const bound = release?.data?.endpoints?.filter(endpoint => endpoint.http) ?? []
  const releaseName = binding.data?.release
  const verified = component.state === 'ready' && binding.state === 'ready' && binding.data?.serving &&
    release?.state === 'ready'
  const routes = verified && releaseName && bound.some(endpoint => endpoint.schema?.kind === 'OpenAPI')
    ? await read('route', value => new Map(bound.map(endpoint => [
      endpoint.name, observedRoute(value, context, endpoint, releaseName),
    ]))) : undefined
  return { selected, registered, bound, verified, routes, component }
}

function CopyExample({ command, operation }: { command: string, operation: Operation }) {
  const [message, setMessage] = useState('')
  const text = useRef<HTMLPreElement>(null)
  async function copy() {
    try {
      await navigator.clipboard.writeText(command)
      setMessage('Example copied.')
    } catch {
      const selection = window.getSelection()
      if (text.current && selection) {
        selection.selectAllChildren(text.current)
        setMessage('Clipboard unavailable. Use your copy shortcut on the selected example.')
      } else {
        setMessage('Clipboard unavailable. Select the example and copy it manually.')
      }
    }
  }
  return (
    <>
      <pre ref={text} style={{
        background: 'var(--osp-bg)', padding: '.85rem', borderRadius: '.5rem', marginBlock: '.7rem', userSelect: 'all',
      }}><code>{command}</code></pre>
      <div className="osp-row">
        <button type="button" className="osp-button" onClick={copy}
          aria-label={`Copy ${operation.method} ${operation.path} example`}>Copy example</button>
        <span role="status">{message}</span>
      </div>
    </>
  )
}

type Route = ReturnType<typeof observedRoute>

function Operations({ content, route }: { content: string, route: Route }) {
  const { operations, notice } = useMemo(() => definition(content), [content])
  const rows = operations.map(operation => ({ operation, preview: example(operation, route) }))
  const usable = rows.filter(row => row.preview.command)
  const first = usable.find(({ operation }) => operation.method === 'GET' && operation.authentication === 'Public')
    ?? usable[0] ?? rows[0]
  return (
    <section className="osp-stack">
      <h3>Operations ({operations.length})</h3>
      {notice && <p>{notice}</p>}
      {'reason' in route ? <p role="status">{route.reason} Examples are unavailable.</p> : usable.length > 0 && (
        <p className="osp-muted">Copy a request to run locally. Replace any placeholders before use.</p>
      )}
      <div>
        {rows.map(row => {
          const { operation, preview } = row
          const { method, path, authentication, parameters } = operation
          const { command, reason, internal, changesData } = preview
          return (
            <details key={`${method} ${path}`} open={first === row} className="osp-card"
              style={{ marginBlockEnd: '.45rem', paddingBlock: '.55rem' }}>
              <summary>
                <strong style={{ color: 'var(--osp-accent)' }}>{method}</strong>{' '}<code>{path}</code>{' '}
                <span className="osp-muted">· {internal ? 'Internal only' : authentication}</span>
              </summary>
              {internal && <p>Authentication · {authentication}</p>}
              {parameters.length > 0 && (
                <ul aria-label="Parameters">
                  {parameters.map(param => (
                    <li key={`${param.location}-${param.name}`}>
                      <code>{param.name}</code> · {param.location}{param.type && ` · ${param.type}`}
                      {param.required ? ' · required' : ' · optional'}
                    </li>
                  ))}
                </ul>
              )}
              {operation.jsonBody && <p>JSON request body</p>}
              {changesData && <p>{method} can change data. Check the target and placeholders before removing the comment marks.</p>}
              {command && <CopyExample command={command} operation={operation} />}
              {reason && (internal || !('reason' in route)) && <p>{reason}</p>}
            </details>
          )
        })}
      </div>
    </section>
  )
}

export function ApiExplorer({ host, data }: {
  host: PortalHost, data: Awaited<ReturnType<typeof apiDetails>>
}) {
  const { selected, registered, bound, verified, routes, component } = data
  const { context, binding, release } = selected
  const [choice, choose] = useState('')
  const endpoint = bound.find(item => item.name === choice)
    ?? bound.find(item => item.schema?.kind === 'OpenAPI') ?? bound[0]
  const schema = endpoint?.schema
  const published = registered.data?.find(item => item.name === endpoint?.name)?.schema
  const native = host.href('definition', context)
  // The shared destination opens the service's default catalogue API. The host
  // does not take our local endpoint selector as a navigation parameter.
  const multiple = bound.length > 1 || (registered.data?.length ?? 0) > 1 || (endpoint && endpoint.name !== 'http')
  const route = endpoint && routes?.state === 'ready' && routes.data?.get(endpoint.name)
  const reason = !verified ? 'A current binding and release are needed.'
    : routes?.state === 'stale' ? 'The route observation is stale.' : `External route · ${limitation(routes)}.`
  return (
    <>
      <div className="osp-row">
        <h2>API in {context.environment}</h2>
        {bound.length > 1 && (
          <label>Endpoint{' '}
            <select value={endpoint?.name} onChange={event => choose(event.target.value)}>
              {bound.map(item => <option key={item.name}>{item.name}</option>)}
            </select>
          </label>
        )}
      </div>
      {binding.data?.release && (
        <p>Bound release <code>{binding.data.release}</code>{endpoint && <> · Endpoint <code>{endpoint.name}</code></>}</p>
      )}
      {!binding.data ? <p>{binding.state === 'empty' ? 'No release is bound here.' : `Binding · ${limitation(binding)}`}</p>
        : !release?.data ? <p>Release definition · {limitation(release)}</p>
        : !release.data.endpoints ? <p>The release endpoints could not be verified.</p>
        : !schema ? <p>This release has no OpenAPI definition for {endpoint?.name ?? 'an HTTP endpoint'}.</p>
        : schema.kind !== 'OpenAPI' || !schema.content ? <p>No readable OpenAPI definition for this endpoint.</p>
        : <Operations key={endpoint?.name} content={schema.content} route={route || { reason }} />}
      <section className="osp-card osp-stack">
        <h3>Registered API</h3>
        {schema?.content && published?.content && registered.state === 'ready' && release?.state === 'ready' ? (
          <p>Endpoint <code>{endpoint?.name}</code> · {schema.content === published.content && schema.kind === published.kind
            ? 'The registered and bound definitions match.' : 'The registered definition differs from the bound release.'}</p>
        ) : native ? <p>The registered definition may differ from what this environment serves.</p>
          : <p>No native API link is available for this selection.</p>}
        {native && multiple && <p>The native portal opens the service’s default API. Its endpoint may differ from this preview.</p>}
        <Actions host={host} context={context} links={[
          ['definition', multiple ? 'Open default API and Try Out' : 'Open registered API and Try Out'],
          ['compare', 'Compare releases'],
        ]} />
      </section>
      <Sources rows={[
        ['Component', component], ['Release binding', binding], ['Component release', release], ['Registered workload', registered],
        ['External route', routes],
      ]} />
    </>
  )
}
