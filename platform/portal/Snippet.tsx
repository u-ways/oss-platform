import { useRef, useState } from 'react'

export function Snippet({ label, text, address }: { label: string, text: string, address?: string }) {
  const [notice, setNotice] = useState('')
  const pre = useRef<HTMLPreElement>(null)
  async function copy() {
    try {
      await navigator.clipboard.writeText(text)
      setNotice(address ? address + ' copied.' : 'Copied.')
    } catch {
      if (pre.current) window.getSelection()?.selectAllChildren(pre.current)
      setNotice('Select the text and use your copy shortcut.')
    }
  }
  return <div className={address ? 'osp-row osp-address' : 'osp-snippet'}>
    {address && <strong>{address}</strong>}
    <pre ref={pre}><code>{text}</code></pre>
    <div className="osp-row">
      <button type="button" className="osp-link" onClick={copy}>Copy {label}</button>
      <span role="status">{notice}</span>
    </div>
  </div>
}

export function TestTarget({ address, value, facts }: {
  address: 'Subject' | 'Base URL', value: string, facts: Record<string, string>
}) {
  return <section aria-label="Development target" className="osp-target">
    <Snippet key={value} address={address} label={address === 'Subject' ? 'subject' : 'URL'} text={value} />
    <dl className="osp-target-facts">
      {Object.entries(facts).map(([key, detail]) =>
        <div key={key}><dt>{key}</dt><dd>{detail}</dd></div>)}
    </dl>
  </section>
}
