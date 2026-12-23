import { useRef, useState } from 'react'

export function CopyExample({ text, label }: { text: string, label: string }) {
  const [message, setMessage] = useState('')
  const example = useRef<HTMLPreElement>(null)
  async function copy() {
    try {
      await navigator.clipboard.writeText(text)
      setMessage('Example copied.')
    } catch {
      const selection = window.getSelection()
      if (example.current && selection) {
        selection.selectAllChildren(example.current)
        setMessage('Clipboard unavailable. Use your copy shortcut on the selected example.')
      } else {
        setMessage('Clipboard unavailable. Select the example and copy it manually.')
      }
    }
  }
  return (
    <>
      <pre ref={example} style={{
        background: 'var(--osp-bg)', padding: '.85rem', borderRadius: '.5rem', marginBlock: '.7rem', userSelect: 'all',
      }}><code>{text}</code></pre>
      <div className="osp-row">
        <button type="button" className="osp-button" onClick={copy}
          aria-label={label}>Copy example</button>
        <span role="status">{message}</span>
      </div>
    </>
  )
}
