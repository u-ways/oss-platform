import { useRef, useState } from 'react'

export function Snippet({ label, text }: { label: string, text: string }) {
  const [notice, setNotice] = useState('')
  const pre = useRef<HTMLPreElement>(null)
  async function copy() {
    try {
      await navigator.clipboard.writeText(text)
      setNotice('Copied.')
    } catch {
      if (pre.current) window.getSelection()?.selectAllChildren(pre.current)
      setNotice('Select the text and use your copy shortcut.')
    }
  }
  return <div className="osp-snippet">
    <pre ref={pre}><code>{text}</code></pre>
    <div className="osp-row">
      <button type="button" className="osp-link" onClick={copy}>Copy {label}</button>
      <span role="status">{notice}</span>
    </div>
  </div>
}
