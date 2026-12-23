import { useMemo, useState } from 'react'
import { httpContract, type HttpOperation, type HttpPayload } from './httpContract'
import { Snippet } from './Snippet'

export { httpDescription } from './httpContract'

function Payload({ content }: { content: HttpPayload }) {
  if (!content) return null
  return <>
    <p className="osp-muted">{content.format}{!content.properties.length && ` · ${content.type}`}</p>
    {content.properties.map(field => <p key={field.name}>
      <strong><code>{field.name}</code></strong>{' '}· {field.type}{field.required && ' · Required'}
      {field.description && <span className="osp-muted"> · {field.description}</span>}
    </p>)}
    {content.sample && <div className="osp-snippet">
      <span className="osp-muted">Example</span>
      <pre><code>{content.sample}</code></pre>
    </div>}
  </>
}

function Operation({ operation }: { operation: HttpOperation }) {
  const { method, path, summary } = operation
  const [expanded, setExpanded] = useState(false)
  return <details className="osp-operation" onToggle={event => setExpanded(event.currentTarget.open)}>
    <summary>
      <span className={'osp-method osp-method-' + method.toLowerCase()}>{method}</span>
      <code>{path}</code>
      <span className="osp-muted">{summary}</span>
    </summary>
    {expanded && <OperationBody operation={operation} />}
  </details>
}

function OperationBody({ operation }: { operation: HttpOperation }) {
  const { auth, inputs, incomplete, body, responses } = operation.inspect()
  return <div className="osp-operation-body osp-stack">
    <p><strong>Authentication</strong> · {auth}</p>
    <div className="osp-message-columns">
      <section>
        <h3>Inputs</h3>
        <ul className="osp-list osp-message-fields">
          {inputs.map(input => <li key={input.location + ':' + input.name}>
            <div className="osp-row">
              <strong><code>{input.name}</code></strong>
              <span>{input.location} · {input.type}</span>
              {input.required && <span className="osp-muted">Required</span>}
            </div>
            {input.description && <p>{input.description}</p>}
            {input.sample && <p>Example · <code>{input.sample}</code></p>}
          </li>)}
          {body && <li>
            <strong>Request body</strong>{body.required && <span className="osp-muted"> · Required</span>}
            {body.description && <p>{body.description}</p>}
            {body.content ? <Payload content={body.content} /> : <p>See source</p>}
          </li>}
          {incomplete ? <li className="osp-muted">See source for additional inputs.</li>
            : !inputs.length && !body && <li className="osp-muted">No inputs listed.</li>}
        </ul>
      </section>
      <section>
        <h3>Responses</h3>
        <ul className="osp-list osp-message-fields">
          {responses.map(response => <li key={response.code}>
            <strong><code>{response.code}</code></strong> · <span>{response.description}</span>
            <Payload content={response.content} />
          </li>)}
          {!responses.length && <li className="osp-muted">See source</li>}
        </ul>
      </section>
    </div>
  </div>
}

export function HttpDefinition({ source, apiPath }: { source: string, apiPath: string }) {
  const doc = useMemo(() => httpContract(source), [source])
  return <section className="osp-page osp-stack osp-message-operation">
    <header className="osp-row osp-between">
      <h2>OpenAPI definition</h2>
      <a className="osp-button" href={apiPath + '/try-out'}>Try out in development</a>
    </header>
    {doc?.operations.length
      ? doc.operations.map(operation => <Operation key={operation.method + operation.path} operation={operation} />)
      : <p role="status">No operations could be previewed. Read the original definition below.</p>}
    {doc && <div className="osp-row osp-between osp-muted">
      <span>OpenAPI {doc.format}{doc.version && ' · Contract v' + doc.version}</span>
      <a href={apiPath}>Back to overview</a>
    </div>}
    <details className="osp-card osp-message-source" open={!doc?.operations.length}>
      <summary>View source</summary>
      <Snippet label="source" text={source} />
    </details>
  </section>
}
