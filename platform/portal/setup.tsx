import { useEffect, useState } from 'react'
import type { Reading } from './access'
import { entries, listing, type Entry } from './catalogue'
import { appProblem, Command, preview, selectedTeam } from './commands'
import { useServices } from './inspection'
import { entityPath, servicePath } from './routes'
import { Status, type PageData } from './session'

function fromSearch(search: string) {
  const query = new URLSearchParams(search)
  if (!query.size) return ''
  return query.size === 1 ? query.get('team') || undefined : undefined
}

function Result({ data, name, team }: { data: PageData, name: string, team: Entry }) {
  const [revision, setRevision] = useState(0)
  const [listingResult, setListing] = useState<Reading<Entry[]>>()
  useEffect(() => {
    if (!revision) return undefined
    const controller = new AbortController()
    setListing({ state: 'loading' })
    listing(data.read, 'component', controller.signal).then(result => {
      if (!controller.signal.aborted) setListing(result)
    }).catch(() => { /* The selection changed. */ })
    return () => controller.abort()
  }, [data.read, revision])
  const list = listingResult ?? data.directory.component
  const match = entries(list).find(item => item.namespace === team.name && item.project === team.name.slice(5) &&
    item.name === name && item.owner === team.ref)
  return <section className="osp-stack">
    <h3>Find the result</h3>
    {match ? <ResultLink key={revision} data={data} service={match} />
      : list.state === 'ready' || list.state === 'empty'
        ? <p>Once registered, the service can take a few minutes to appear in the catalogue.</p>
        : <Status name="services" result={list} retry={() => setRevision(value => value + 1)} />}
    {list.state !== 'denied' && list.state !== 'unavailable' && <div>
      <button className="osp-link" type="button" disabled={list.state === 'loading'}
        onClick={() => setRevision(value => value + 1)}>Check the catalogue again</button>
    </div>}
  </section>
}

function ResultLink({ data, service }: { data: PageData, service: Entry }) {
  const { services, loading, denied } = useServices(data, [service])
  const verified = services[0]
  if (!verified) return <Status result={{ state: loading ? 'loading' : denied ? 'denied' : 'unavailable' }}
    name="this service" retry={data.retry} />
  const environment = data.registry.service && verified.access.get('development') === 'allowed' ? 'development' : undefined
  return <a className="osp-title" href={servicePath(data.registry, service, environment)}>Open {service.name}</a>
}

function Prerequisites() {
  return <section className="osp-card osp-stack">
    <h2>Before you begin</h2>
    <ol className="osp-steps">
      <li>Check you’re a member of the team in ThunderID.</li>
      <li>In the platform checkout, run <code>just install-tools</code> and <code>just install-desk-tools</code>.</li>
      <li>Sign in to GitHub with the repository owner account using <code>gh auth login</code>.</li>
      <li>Keep <code>just open-tunnels openchoreo</code> running in another terminal. Sign in with <code>just login-occ</code>.</li>
    </ol>
    <Command text="just run-osp doctor" label="doctor" />
    <a href="https://github.com/u-ways/oss-platform/blob/main/docs/osp-cli.md#create-an-app"
      target="_blank" rel="noopener noreferrer">Open the app creation guide</a>
  </section>
}

export function Setup({ search, ...data }: PageData & { search: string }) {
  const { account, directory, draft, retry } = data
  const previous = draft.preview?.account === account ? draft.preview : undefined
  const [choice, setChoice] = useState(() => previous?.team ?? fromSearch(search))
  const [name, setName] = useState(previous?.name ?? '')
  const [multiline, setMultiline] = useState(false)
  const teams = entries(directory.group)
  const team = selectedTeam(choice ?? '', teams)
  const teamError = (choice !== '' && !team && directory.group.state !== 'loading') || choice === undefined
  const problem = multiline ? 'Use a single line for the app name.' : name ? appProblem(name, teams) : undefined
  const command = !problem && directory.group.state === 'ready' ? preview(name, choice ?? '', teams) : undefined
  useEffect(() => {
    if (choice && command) draft.preview = { account, team: choice, name }
    else if (directory.group.state !== 'loading') delete draft.preview
  }, [account, choice, command, directory.group.state, draft, name])

  return <main className="osp-page osp-stack">
    <div className="osp-row"><a href="/">Home</a><a href="/teams">Teams</a>{team && <a href={entityPath(team)}>{team.title}</a>}</div>
    <header className="osp-heading">
      <h1>Create a service</h1>
      <p className="osp-muted">Preview the osp command for your terminal. Nothing runs in the portal.</p>
    </header>
    <div className="osp-home">
      <div className="osp-stack">
        <section className="osp-card osp-stack">
          <h2>Choose a team and an app name</h2>
          <Status name="teams" result={directory.group} retry={retry}>
            No teams available. <a href="/teams">Find out how to request a team</a>.
          </Status>
          <div className="osp-grid">
            <div>
              <label className="osp-field">Team
                <select value={team ? choice : ''} onChange={event => setChoice(event.currentTarget.value)}
                  aria-invalid={teamError} aria-describedby={teamError ? 'osp-team-error' : undefined}
                  disabled={directory.group.state !== 'ready'} required>
                  <option value="">Choose a team</option>
                  {teams.map(item => <option key={item.ref} value={item.name.slice(5)}>{item.title}</option>)}
                </select>
              </label>
              {teamError && <p id="osp-team-error" className="osp-error" role="alert">Choose a listed team.</p>}
            </div>
            <div>
              <label className="osp-field">App name
                <input value={name} autoComplete="off" autoCapitalize="none" spellCheck={false} required
                  aria-invalid={!!problem} aria-describedby="osp-name-hint"
                  onChange={event => { setName(event.currentTarget.value); setMultiline(false) }}
                  onPaste={event => {
                    if (/[\r\n]/.test(event.clipboardData.getData('text'))) {
                      event.preventDefault()
                      setName('')
                      setMultiline(true)
                    }
                  }} />
              </label>
              <p id="osp-name-hint" className={problem ? 'osp-error' : 'osp-muted'} aria-live="polite">
                {problem ?? '3 to 40 lower-case letters, digits and single hyphens.'}
              </p>
            </div>
          </div>
        </section>
        {command && team && <section className="osp-card osp-stack" aria-labelledby="osp-preview">
          <h2 id="osp-preview">Preview in the terminal</h2>
          <Command text={command} label="dry run" />
          <p>A dry run changes nothing. It checks the name and team against your local checkout. Review the plan before creating the app.</p>
          <h3>What creation would do</h3>
          <ol className="osp-steps">
            <li>Prepare the repository <code>u-ways/{name}</code> by default and record ownership for {team.title}.</li>
            <li>Register the Component in project <code>{choice}</code> in <code>{team.name}</code>.</li>
            <li>Wait for external CI to publish an image. Make the first GHCR package public.</li>
            <li>Register the Workload in OpenChoreo and wait for deployment to <code>development</code>.</li>
          </ol>
          <Result key={command} data={data} name={name} team={team} />
        </section>}
      </div>
      <Prerequisites />
    </div>
  </main>
}
