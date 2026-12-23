import { useEffect, useState, type ReactNode } from 'react'
import { failure, fields, ReadError, type Read, type Reading } from './access'
import { entries, entry, receiptGraph, type Entry } from './catalogue'
import { CopyExample } from './CopyExample'
import { firstEnvironment, useServices, type Service } from './inspection'
import { MessageOperation } from './MessageOperation'
import { receiptDigest } from './receiptDigest'
import { entityPath, servicePath } from './routes'
import { Status, type PageData } from './session'

const maxSourceBytes = 8192 // Same ceiling as the application contract validator.

// The application and AsyncAPI parser validate this exact file before packaging.
// Never dereference arbitrary catalogue documents or evaluate their regexes.
export async function readMessage(read: Read, api: Entry, signal: AbortSignal) {
  if (!api.message || !globalThis.crypto?.subtle) throw new ReadError()
  const result = fields(await read('entities/by-query', {
    filter: `kind=api,metadata.namespace=${api.namespace},metadata.name=${api.name}`, limit: '1',
    fields: 'kind,metadata.name,metadata.namespace,metadata.annotations,metadata.labels,relations,spec.owner,spec.system,spec.type,spec.definition',
  }, signal))
  if (!Array.isArray(result.items) || result.items.length !== 1 || !result.pageInfo ||
      typeof result.pageInfo !== 'object' || Array.isArray(result.pageInfo) ||
      fields(result.pageInfo).nextCursor != null || (result.totalItems !== undefined && result.totalItems !== 1)) throw new ReadError()
  const current = entry(result.items[0], 'api')
  const source = fields(fields(result.items[0]).spec).definition
  if (current?.ref !== api.ref || !current.message || current.message.sender !== api.message.sender ||
      current.message.receiver !== api.message.receiver || typeof source !== 'string' ||
      source.length > maxSourceBytes) throw new ReadError()
  const bytes = new TextEncoder().encode(source)
  if (bytes.length > maxSourceBytes) throw new ReadError()
  const hash = await crypto.subtle.digest('SHA-256', bytes)
  signal.throwIfAborted()
  if (Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, '0')).join('') !== receiptDigest) throw new ReadError()

  const doc = JSON.parse(source)
  const channel = doc.channels.receipts
  const message = channel.messages.ReceiptRequested
  const schema = message.payload
  const properties = schema.properties as Record<string, { type: string, description: string, pattern: string }>
  return {
    source, version: doc.info.version as string, format: doc.asyncapi as string, description: doc.info.description as string,
    channel: channel.address as string, action: doc.operations.requestReceipt.action as string, name: message.name as string,
    contentType: message.contentType as string,
    example: JSON.stringify(message.examples[0].payload, null, 2),
    properties: Object.entries(properties).map(([name, field]) => ({ name, ...field, required: schema.required.includes(name) })),
  }
}

type Graph = NonNullable<ReturnType<typeof receiptGraph>>
type MessageProps = PageData & { selected?: Entry, mode: 'message' | 'definition' | 'try-out' | 'architecture' | 'summary' }

export function Receipts(props: MessageProps) {
  const { directory, selected, retry } = props
  const graph = receiptGraph(directory, selected)
  if (!graph) {
    const result = [directory.api, directory.component].find(item => !['ready', 'empty'].includes(item.state))
    return <Status result={result ?? { state: 'empty' }} name="this message" retry={retry}>
      This message is unavailable. <a href="/api-docs">Browse APIs</a>
    </Status>
  }
  return <VerifiedMessage {...props} graph={graph} />
}

function VerifiedMessage(props: MessageProps & { graph: Graph }) {
  const { graph, registry, preferences, directory, selected, mode, retry } = props
  const { api, sender, receiver, broker } = graph
  const details = mode === 'message' || mode === 'architecture'
  const choices = [sender, receiver, broker].filter((item): item is Entry =>
    !!item && (details || item === sender || item === selected))
  const { services, loading, denied } = useServices(props, choices, details ? 'recent' : 'none')
  const find = (choice?: Entry) => services.find(service => service.item.ref === choice?.ref)
  const publisher = find(sender)
  if (!publisher || (selected && !find(selected))) {
    return <Status result={{ state: loading ? 'loading' : denied ? 'denied' : 'unavailable' }} name="this message" retry={retry} />
  }
  const worker = find(receiver)
  const queue = find(broker)
  function link(service: Service) {
    const env = registry.service ? firstEnvironment(service, preferences.saved) : undefined
    return <a href={servicePath(registry, service.item, env)}>{service.item.name}</a>
  }
  function owner(entity: Entry) {
    const team = entries(directory.group).find(item => item.ref === entity.owner)
    return team && <a href={entityPath(team)}>{team.title}</a>
  }

  const team = owner(api)
  const platform = queue && owner(queue.item)
  const roles = <dl className="osp-message-roles">
    {mode === 'message' && !selected && <div><dt>Owner</dt><dd>{team ?? 'Unavailable'}</dd></div>}
    <div><dt>Sends</dt><dd>{link(publisher)}</dd></div>
    <div><dt>Receives</dt><dd>{worker ? link(worker) : 'Unavailable'}</dd></div>
    {queue && <div><dt>Broker</dt><dd>{link(queue)}{platform && <> · {platform}</>}</dd></div>}
  </dl>
  if (mode === 'summary' || mode === 'architecture') return <section className="osp-card osp-stack">
    {mode === 'architecture' && <h2>Declared messaging</h2>}
    <p>{selected?.ref === sender.ref ? 'Declared sender for' : 'Declared receiver for'}{' '}
      <a className="osp-title" href={entityPath(api)}>{api.title}</a> · AsyncAPI · Development only</p>
    {mode === 'summary' && <p className="osp-muted">
      Runs on demand via <code>{selected?.ref === sender.ref ? 'publish()' : 'work()'}</code> in <code>receipt.py</code>.
    </p>}
    {mode === 'architecture' && <>{roles}<p className="osp-muted">Catalogue relationships describe intent. They do not confirm traffic.</p></>}
  </section>
  return <Document {...props} api={api} roles={roles} owner={team} />
}

function Document({ api, read, mode, retry, selected, roles, owner, account, draft, tryReceipt }: MessageProps & {
  api: Entry, roles: ReactNode, owner: ReactNode
}) {
  const [result, setResult] = useState<Reading<Awaited<ReturnType<typeof readMessage>>>>({ state: 'loading' })
  useEffect(() => {
    const controller = new AbortController()
    readMessage(read, api, controller.signal).then(data => {
      if (!controller.signal.aborted) setResult({ state: 'ready', data, observedAt: new Date().toISOString() })
    }).catch(error => { if (!controller.signal.aborted) setResult(failure(error)) })
    return () => controller.abort()
  }, [api, read])
  if (result.state !== 'ready') return <Status result={result} name="the message definition" retry={retry} />
  const doc = result.data
  const apiPath = entityPath(api)
  if (mode === 'definition' || mode === 'try-out') return <MessageOperation
    doc={doc} apiPath={apiPath} runner={mode === 'try-out' ? { account, draft, tryReceipt } : undefined} />
  if (!selected) return <section className="osp-page osp-stack" aria-label="Message overview">
    <div className="osp-card osp-stack">
      <h2>About this API</h2>
      <p>{doc.description}</p>
      {roles}
      <div className="osp-row">
        <a className="osp-button" href={apiPath + '/definition'}>View definition</a>
        <a className="osp-button osp-primary" href={apiPath + '/try-out'}>Try out in development</a>
      </div>
    </div>
  </section>
  return <section className="osp-card osp-stack" aria-label="Message contract">
    <header className="osp-row osp-between">
      <h2>{api.title}</h2>
      <span>AsyncAPI {doc.format} · Contract v{doc.version}{owner && <> · Owned by {owner}</>}</span>
    </header>
    <p>{doc.description} This declaration does not confirm deployment or delivery.</p>
    <div className="osp-stack osp-message">
      <p><strong>{doc.name}</strong> · <code>{doc.action}</code> on <code>{doc.channel}</code></p>
      {roles}
    </div>
    <div className="osp-grid">
      <section>
        <h3>Synthetic JSON example</h3>
        <CopyExample label="Copy example" text={doc.example} />
      </section>
      <div className="osp-stack">
        <details>
          <summary>Payload schema</summary>
          <p>A JSON object with these fields only.</p>
          <ul className="osp-list">
            {doc.properties.map(field => <li key={field.name}>
              <code>{field.name}</code> · {field.type} · {field.required ? 'required' : 'optional'}
              <p>{field.description}</p>
              <code>{field.pattern}</code>
            </li>)}
          </ul>
        </details>
        <a href={entityPath(api) + '/definition'}>Open definition</a>
      </div>
    </div>
  </section>
}
