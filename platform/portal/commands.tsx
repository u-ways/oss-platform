import { useRef, useState } from 'react'
import { teamName, type Entry } from './catalogue'

// The parity test calls osp.naming.check_app_name with the same examples.
export const reserved = ['oss-platform', 'fastapi-app-template', 'oss-security-workflows']

export function selectedTeam(name: string, teams: Entry[]) {
  if (!teamName(name)) return undefined
  return teams.find(team => team.kind === 'group' && team.name === `team-${name}` &&
    team.namespace === 'default' && team.ref === `group:default/team-${name}`)
}

export function appProblem(name: string, teams: Entry[]) {
  if (name.length < 3 || name.length > 40 || !/^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$/.test(name)) {
    return 'Use 3 to 40 lower-case letters, digits and single hyphens. Start with a letter and end with a letter or digit.'
  }
  if (reserved.includes(name)) return 'This repository name is reserved. Choose another app name.'
  if (selectedTeam(name, teams)) return 'App and team names must differ. Choose another app name.'
  return undefined
}

export function preview(name: string, team: string, teams: Entry[]) {
  if (!selectedTeam(team, teams) || appProblem(name, teams)) return undefined
  return `just run-osp app create ${name} --team ${team} --dry-run`
}

function Copy({ text, label }: { text: string, label: string }) {
  const code = useRef<HTMLElement>(null)
  const [state, setState] = useState<'idle' | 'copying' | 'copied' | 'failed'>('idle')
  async function copy() {
    setState('copying')
    try {
      await navigator.clipboard.writeText(text)
      setState('copied')
    } catch {
      setState('failed')
      if (code.current) {
        code.current.focus()
        window.getSelection()?.selectAllChildren(code.current)
      }
    }
  }
  return <div className="osp-command">
    <code ref={code} tabIndex={0}>{text}</code>
    <button type="button" className="osp-button" disabled={state === 'copying'} onClick={copy}>Copy {label}</button>
    {state === 'copied' && <p role="status">Copied to the clipboard. Nothing has run.</p>}
    {state === 'failed' && <p role="alert">Copy failed. Select the command and copy it manually.</p>}
  </div>
}

// Reset feedback, including an in-flight clipboard operation, when scope changes.
export function Command({ text, label }: { text: string, label: string }) {
  return <Copy key={text} text={text} label={label} />
}

export function AppsCommand({ team }: { team: Entry }) {
  const name = team.name.slice(5)
  if (!selectedTeam(name, [team])) return null
  return <details>
    <summary>List apps in the terminal</summary>
    <Command text={`just run-osp app list --team ${name}`} label="app list" />
  </details>
}
