import { useEffect, useRef, useState } from 'react'
import type { readMessage } from './receipts'
import type { PageData } from './session'
import { Snippet, TestTarget } from './Snippet'
import { formats, newExample, unconfirmed, type Example, type Outcome } from './receiptRun'

type Message = Awaited<ReturnType<typeof readMessage>>
type Runner = Pick<PageData, 'account' | 'draft' | 'tryReceipt'>
type Props = { doc: Message, apiPath: string, runner?: Runner }

function Definition({ doc }: { doc: Message }) {
  return <div className="osp-message-columns">
    <section>
      <h3>Message fields</h3>
      <ul className="osp-list osp-message-fields">
        {doc.properties.map(({ name, type, description, pattern, required }) => <li key={name}>
          <div className="osp-row"><strong><code>{name}</code></strong><span>{type}</span>
            {required && <span className="osp-muted">Required</span>}
          </div>
          <p>{description}</p>
          <code className="osp-muted">{pattern}</code>
        </li>)}
      </ul>
    </section>
    <section>
      <h3>Example payload</h3>
      <Snippet label="example" text={doc.example} />
    </section>
  </div>
}

const outcomes = {
  queued: ['Queued', 'The broker accepted the message. Worker processing is unconfirmed.'],
  processed: ['Processed', 'The test worker recorded and acknowledged this receipt.'],
  duplicate: ['Duplicate', 'This request ID has already been accepted.'],
}

function Result({ outcome, example, doc }: { outcome: Outcome, example: Example, doc: Message }) {
  if (outcome.status === 'error') return <p role="alert" className="osp-error">{outcome.message}</p>
  const [title, description] = outcomes[outcome.status]
  const report = JSON.stringify({ environment: 'development', channel: doc.channel, version: doc.version,
    ...example, status: outcome.status, sequence: outcome.sequence }, null, 2)
  return <section className="osp-message-result" aria-label="Run result">
    <div role="status" className="osp-stack">
      <h3>{title} · Sequence {outcome.sequence}</h3>
      <p>{description}</p>
    </div>
    <Snippet label="result" text={report} />
  </section>
}

function Composer({ doc, account, draft, tryReceipt }: Runner & { doc: Message }) {
  const saved = draft.receipt?.account === account ? draft.receipt : undefined
  const [example, edit] = useState(() => saved?.example ?? newExample())
  const [running, setRunning] = useState(false)
  const [result, setResult] = useState<Outcome | undefined>(saved?.result)
  const active = useRef<AbortController>()
  useEffect(() => () => active.current?.abort(), [])
  const fields = Object.keys(formats) as (keyof Example)[]
  const valid = fields.every(name => formats[name].test(example[name]))
  useEffect(() => {
    // A recheck aborts the old request. Preserve its ID without replaying it.
    if (valid) draft.receipt = { account, example, result: running ? { status: 'error', message: unconfirmed } : result }
    else delete draft.receipt
  }, [account, draft, example, result, running, valid])
  function update(next: Example) {
    if (active.current) return
    edit(next)
    setResult(undefined)
  }
  async function run() {
    if (!valid || active.current) return
    const controller = new AbortController()
    active.current = controller
    setRunning(true)
    setResult(undefined)
    const response = await tryReceipt(example, controller.signal)
    if (!controller.signal.aborted) {
      setResult(response)
      active.current = undefined
      setRunning(false)
    }
  }
  const done = result && result.status !== 'error'
  return <div className="osp-message-columns">
    <section className="osp-stack">
      <header className="osp-row osp-between">
        <h3>Message</h3>
        <button type="button" className="osp-link" onClick={() => update(newExample())}
          disabled={running}>New example</button>
      </header>
      {fields.map(name => {
        const invalid = !formats[name].test(example[name])
        const prefix = name === 'requestId' ? 'receipt-' : 'payment-'
        return <div className="osp-stack osp-id" key={name}>
          <div className="osp-row">
            <label htmlFor={'osp-' + name}>{name === 'requestId' ? 'Request ID' : 'Payment ID'}</label>
            <code className="osp-muted">{name}</code>
          </div>
          <input id={'osp-' + name} type="text" required autoComplete="off" autoCapitalize="off"
            maxLength={64} spellCheck={false} value={example[name]} disabled={running}
            aria-invalid={invalid} aria-describedby={'osp-hint-' + name}
            onChange={event => update({ ...example, [name]: event.target.value })} />
          <span id={'osp-hint-' + name} className={invalid ? 'osp-error' : 'osp-muted'}>
            {invalid ? <>Use <code>{prefix}</code> followed by 16 digits or letters a–f.</>
              : doc.properties.find(item => item.name === name)?.description}
          </span>
        </div>
      })}
      <div className="osp-row">
        <button type="button" className="osp-button osp-primary" disabled={!valid || running || done}
          onClick={run}>{running ? 'Sending…' : 'Send message'}</button>
        <span className="osp-muted" role="status">{running ? 'Waiting for development…'
          : done ? 'Choose New example for another test.' : valid ? 'Valid payload' : 'Check the highlighted fields.'}</span>
      </div>
    </section>
    <section aria-label="Development test" className="osp-stack osp-message-preview">
      {done ? null : <>
        <h3>JSON preview</h3>
        {valid ? <Snippet key={JSON.stringify(example)} label="example" text={JSON.stringify(example, null, 2)} />
          : <p className="osp-muted">The preview will return when both IDs are valid.</p>}
      </>}
      {result && <Result outcome={result} example={example} doc={doc} />}
    </section>
  </div>
}

export function MessageOperation({ doc, apiPath, runner }: Props) {
  return <section className="osp-page osp-stack osp-message-operation">
    <header className="osp-stack">
      <div className="osp-row osp-between">
        <div className="osp-row">
          <h2>{runner ? 'Test a receipt' : 'AsyncAPI definition'}</h2>
          {runner && <span className="osp-environment">Development only</span>}
        </div>
        <a className={runner ? 'osp-link' : 'osp-button'} href={apiPath + (runner ? '/definition' : '/try-out')}>
          {runner ? 'View definition' : 'Try out in development'}
        </a>
      </div>
      {runner && <p>This test sends a synthetic receipt. No payment or email is sent.</p>}
    </header>
    {runner && <TestTarget address="Subject" value={doc.channel} facts={{
      Broker: 'NATS JetStream (isolated)', Stream: 'TRY', Consumer: 'RUN', Acknowledgement: 'Explicit after processing',
    }} />}
    <details className="osp-operation" open>
      <summary>
        <span className="osp-send">{doc.action.toUpperCase()}</span>
        <code>{runner ? doc.name : doc.channel}</code>
        <span className="osp-muted">{runner ? doc.contentType : doc.name}</span>
      </summary>
      <div className="osp-operation-body">
        {runner ? <Composer doc={doc} {...runner} /> : <Definition doc={doc} />}
      </div>
    </details>
    {!runner && <>
      <div className="osp-row osp-between osp-muted">
        <span>AsyncAPI {doc.format} · Contract v{doc.version}</span>
        <a href={apiPath}>Back to overview</a>
      </div>
      <details className="osp-card osp-message-source">
        <summary>View source</summary>
        <Snippet label="source" text={doc.source} />
      </details>
    </>}
  </section>
}
