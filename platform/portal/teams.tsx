import { useEffect, useMemo, useState } from 'react'
import { entries, providedBy, type Directory, type Entry } from './catalogue'
import { teamsCompanion } from './gateway'
import { AppsCommand, Command } from './commands'
import { firstEnvironment, useServices } from './inspection'
import { Favourite } from './personal'
import { entityPath, servicePath } from './routes'
import { Status, type PageData } from './session'

export function teamProject(directory: Directory, team: Entry) {
  return entries(directory.system).find(project => project.owner === team.ref &&
    project.namespace === team.name && project.name === team.name.slice(5))
}

function TeamIdentity({ team, directory }: { team: Entry, directory: Directory }) {
  const project = teamProject(directory, team)
  return <div className="osp-identity">
    <span className="osp-symbol" aria-hidden="true">
      <svg width="26" height="26" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round">
        <circle cx="9" cy="8" r="3.5" />
        <path d="M2 20v-1a6 6 0 0 1 6-6h2a6 6 0 0 1 6 6v1M16 5a3.5 3.5 0 0 1 0 6.5M18 14a6 6 0 0 1 4 5.5" />
      </svg>
    </span>
    <div className="osp-grow">
      <h1>{project?.title ?? team.title}</h1>
      <p className="osp-muted">{project?.description ?? team.name}</p>
    </div>
  </div>
}

function ManageTeams() {
  return <section className="osp-card osp-stack">
    <h2>Team management</h2>
    <p>Prepare changes for review on your paired workstation.</p>
    <div className="osp-row">
      <a href={teamsCompanion} className="osp-button" target="_blank" rel="noopener noreferrer">Manage teams</a>
      <span className="osp-muted">Opens a new tab</span>
    </div>
    <details>
      <summary>Companion unavailable?</summary>
      <p>Run <code>just serve-teams</code> in a private terminal in your platform checkout.
        Keep it running, reopen Manage teams and pair there with the single-use code. Never share the code or tokens.</p>
    </details>
  </section>
}

export function Teams({ directory, retry }: PageData) {
  const [search, setSearch] = useState('')
  const matches = entries(directory.group).filter(team => {
    const project = teamProject(directory, team)
    return [team.name, team.title, project?.title, project?.description].some(value =>
      value?.toLowerCase().includes(search.trim().toLowerCase()))
  })
  return <main className="osp-page osp-stack">
    <header className="osp-heading osp-row osp-between">
      <div>
        <h1>Teams</h1>
        <p className="osp-muted">Find a service, its owner and how to request access.</p>
      </div>
      <a className="osp-button" href="/">Developer home</a>
    </header>
    <div className="osp-home">
      <section className="osp-card osp-stack" aria-label="Team directory">
        <label className="osp-field">Search teams
          <input type="search" value={search} onChange={event => setSearch(event.currentTarget.value)}
            autoComplete="off" maxLength={80} />
        </label>
        <Status name="teams" result={directory.group} retry={retry}>
          No teams to show. <a href="/catalog">Browse the catalogue</a> or prepare a team for review.
        </Status>
        {directory.group.state === 'ready' && !matches.length &&
          <div className="osp-row"><p role="status">No matching teams.</p>
            <button type="button" className="osp-link" onClick={() => setSearch('')}>Clear search</button></div>}
        <ul className="osp-list">
          {matches.map(team => {
            const project = teamProject(directory, team)
            return <li key={team.ref}>
              <a className="osp-title" href={entityPath(team)}>{project?.title ?? team.title}</a>
              <p className="osp-muted">{project?.description ?? team.name}</p>
            </li>
          })}
        </ul>
        {directory.system.state !== 'empty' && <Status result={directory.system} name="project details" retry={retry} />}
        <details>
          <summary>List teams in the terminal</summary>
          <p>Show team files in your checkout, including unpublished changes.</p>
          <Command text="just run-osp team list" label="team list" />
        </details>
      </section>
      <ManageTeams />
    </div>
  </main>
}

export function GroupOverview(props: PageData & { teamRef: string }) {
  const { directory, retry, teamRef } = props
  const team = entries(directory.group).find(item => item.ref === teamRef)
  if (!team) return <section className="osp-page osp-stack">
    <h1>Team overview</h1>
    {directory.group.state === 'ready' || directory.group.state === 'empty'
      ? <p>This team is no longer available.</p>
      : <Status name="this team" result={directory.group} retry={retry} />}
    <a href="/teams">Find a team</a>
  </section>
  return <Overview {...props} team={team} />
}

function Overview(props: PageData & { team: Entry }) {
  const { team, directory, retry, registry, preferences } = props
  const { remember } = preferences
  useEffect(() => { remember(team.ref) }, [remember, team.ref])
  const slug = team.name.slice(5)
  const projects = entries(directory.system).filter(project => project.owner === team.ref)
  const candidates = useMemo(() => {
    const direct = entries(directory.api).filter(api => api.owner === team.ref)
    return entries(directory.component).filter(service =>
      service.owner === team.ref || direct.some(api => providedBy(api, service)))
  }, [team, directory.component, directory.api])
  const summary = useServices(props, candidates, registry.service ? 'recent' : 'none')
  const owned = summary.services.filter(service => service.item.owner === team.ref)
  // The API listing alone is insufficient. The caller must be able to read
  // the provider as well, even if the API names this team as its owner.
  const apis = entries(directory.api).filter(api => summary.services.some(({ item }) =>
    (api.owner === team.ref || item.owner === team.ref) && providedBy(api, item)))
  const create = `/start-service?team=${slug}`
  const complete = (state: string) => state === 'ready' || state === 'empty'
  const checked = complete(directory.component.state) && !summary.loading && !summary.denied && !summary.unavailable
  const pending = !complete(directory.component.state) ? directory.component
    : summary.loading ? { state: 'loading' as const }
    : summary.denied ? { state: 'denied' as const }
    : summary.unavailable ? { state: 'unavailable' as const } : undefined

  return <section className="osp-page osp-team osp-stack">
    <div className="osp-row"><a href="/">Home</a><a href="/teams">All teams</a></div>
    <header className="osp-heading osp-row osp-between">
      <TeamIdentity team={team} directory={directory} />
      <a className="osp-button osp-primary" href={create}>Create a service</a>
    </header>
    <div className="osp-home">
      <section className="osp-card osp-stack" aria-labelledby="osp-owned">
        <h2 id="osp-owned">What this team owns</h2>
        <div className="osp-resources">
          <section>
            <h3>Projects</h3>
            <ul className="osp-list">
              {projects.map(project => <li key={project.ref}>
                <a className="osp-title" href={entityPath(project)}>{project.title}</a>
                <p className="osp-muted">{project.namespace} / {project.name}</p>
              </li>)}
            </ul>
            {complete(directory.system.state)
              ? !projects.length && <p>No visible projects.</p>
              : <Status name="projects" result={directory.system} retry={retry} />}
          </section>
          <section>
            <h3>Services</h3>
            <ul className="osp-list">
              {owned.map(service => <li key={service.item.ref} className="osp-row osp-between">
                <div className="osp-grow">
                  <a className="osp-title" href={servicePath(registry, service.item,
                    registry.service ? firstEnvironment(service, preferences.saved) : undefined)}>{service.item.name}</a>
                  {service.source && <> · <a aria-label={'Source for ' + service.item.name}
                    href={service.source} target="_blank" rel="noopener noreferrer">Source</a></>}
                  <p className="osp-muted">{service.item.namespace} / {service.item.project}</p>
                </div>
                <Favourite service={service.item} preferences={preferences} />
              </li>)}
            </ul>
            {checked && !owned.length && <p>No services are visible to you. <a href={create}>Start the guided setup</a>.</p>}
            {pending && <Status result={pending} name="services" retry={retry} />}
            {owned.length > 0 && !complete(directory.environment.state) &&
              <Status result={directory.environment} name="environments" retry={retry} />}
          </section>
          <section>
            <h3>APIs</h3>
            <ul className="osp-list">
              {apis.map(api => <li key={api.ref}>
                <a className="osp-title" href={entityPath(api)}>{api.title}</a>
                {api.message && <span className="osp-muted"> · AsyncAPI</span>}
              </li>)}
            </ul>
            {!complete(directory.api.state) ? <Status name="APIs" result={directory.api} retry={retry} />
              : !checked ? <p className="osp-muted">Only APIs with verified providers can be shown.</p>
              : !apis.length && <p>No visible APIs.</p>}
          </section>
        </div>
        <AppsCommand team={team} />
      </section>
      <aside className="osp-stack" aria-label="Team actions">
        <section className="osp-card osp-stack">
          <h2>Request access</h2>
          <p>Ask for a reviewed change to add your ThunderID username to{' '}
            <code>members</code> in <code>teams/{slug}.yaml</code>.</p>
          <details>
            <summary>How is access published?</summary>
            <p>Ownership alone grants no access. After checks, review and merge, the operator runs <code>just plan-teams</code> from a clean,
              updated <code>main</code>. If the plan matches, they run <code>just apply-teams</code>.
              Once the controller updates ThunderID, sign out and back in.</p>
          </details>
        </section>
        <ManageTeams />
      </aside>
    </div>
  </section>
}
