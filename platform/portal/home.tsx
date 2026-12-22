import { useId, useMemo, useState } from 'react'
import type { Reading } from './access'
import type { Binding } from './bindings'
import { entries, visibleService, type Directory, type Entry } from './catalogue'
import { firstEnvironment, useServices, type Service } from './inspection'
import { Favourite, type Preferences } from './personal'
import { entityPath, scopeOf, servicePath } from './routes'
import { Observed, Status, type PageData } from './session'

const batch = 12

function Projects({ directory, retry }: PageData) {
  const projects = entries(directory.system)
  const teams = entries(directory.group)
  return <section className="osp-card osp-stack" aria-labelledby="osp-projects">
    <div className="osp-row osp-between">
      <h2 id="osp-projects">Projects</h2>
      <a href="/catalog">Browse catalogue</a>
    </div>
    <Status result={directory.system} retry={retry} name="projects">
      No projects to show. <a href="/teams">Find a team to request access</a>.
    </Status>
    <ul className="osp-list">
      {projects.slice(0, 6).map(project => {
        const owner = teams.find(item => item.ref === project.owner)
        return <li key={project.ref} className="osp-row osp-between">
          <div>
            <a className="osp-title" href={entityPath(project)}>{project.title}</a>
            <p className="osp-muted">{project.namespace}</p>
          </div>
          {owner && <a href={entityPath(owner)}>Open {owner.title} team</a>}
        </li>
      })}
    </ul>
  </section>
}

type Summary = ReturnType<typeof useServices>

function progress(summary: Summary, directory: Directory, deployments: boolean): Reading<never> | undefined {
  for (const list of [directory.component, directory.environment, directory.group]) {
    if (!('data' in list) && list.state !== 'empty') return { state: list.state }
  }
  const states = deployments ? summary.services.map(service => service.deployments.state) : []
  if (summary.loading || states.includes('loading')) return { state: 'loading' }
  if (summary.unavailable || states.includes('unavailable') ||
      deployments && summary.services.some(service => [...service.access.values()].includes('unavailable'))) {
    return { state: 'unavailable' }
  }
  if (summary.denied || states.includes('denied')) return { state: 'denied' }
  return undefined
}

type HomeSection = PageData & { summary: Summary }

function Deployments({ directory, retry, registry, summary, preferences }: HomeSection) {
  const progressState = progress(summary, directory, true)
  const deployments = summary.services.flatMap(({ item, deployments: result }) =>
    result.state === 'ready' ? result.data.map(binding => ({ item, binding, observedAt: result.observedAt })) : [])
  const dated = deployments.filter(row => !!row.binding.updated).sort((a, b) =>
    Date.parse(b.binding.updated!) - Date.parse(a.binding.updated!)).slice(0, 5)
  return <section className="osp-card osp-stack" aria-labelledby="osp-latest">
    <div className="osp-row osp-between">
      <h2 id="osp-latest">Recent deployments</h2>
      <button className="osp-link" type="button" onClick={retry}>Refresh</button>
    </div>
    <ul className="osp-list">
      {dated.map(({ item, binding, observedAt }) =>
        <Deployment key={item.ref + '/' + binding.environment} {...{ item, binding, observedAt, registry, preferences }} />)}
    </ul>
    {progressState ? <Status result={progressState} name="deployment details" retry={retry} />
      : deployments.length === 0 && <p>No deployments to show in accessible environments. <a href="/teams">Find a service by team</a>.</p>}
    {deployments.some(row => !row.binding.updated) &&
      <p className="osp-muted">Some bindings have no recorded date. <a href="/catalog">Check the catalogue</a>.</p>}
  </section>
}

function Deployment({ item, binding, observedAt, registry, preferences }: {
  item: Entry, binding: Binding, observedAt: string, registry: PageData['registry'], preferences: Preferences
}) {
  const scope = scopeOf(item, binding.environment)
  const description = useId()
  return <li className="osp-row osp-between">
    <div className="osp-grow">
      <a className="osp-title" aria-describedby={description}
        href={servicePath(registry, item, binding.releaseName ? binding.environment : undefined)}
        onClick={() => binding.releaseName && preferences.visit(scope)}>{item.name} · {binding.environment}</a>
      <p className="osp-muted" id={description}>{item.namespace} / {item.project} · {binding.lastSpecUpdateTime ? 'Updated' : 'Created'} <Observed at={binding.updated!} /></p>
    </div>
    <div>
      <span className="osp-status" data-state={binding.state}>Binding · {binding.state}</span>
      <p className="osp-muted">Observed <Observed at={observedAt} /></p>
    </div>
    <Favourite service={item} preferences={preferences} />
  </li>
}

function ServiceLink({ service, registry, preferences, environment }: {
  service: Service, registry: PageData['registry'], preferences: Preferences, environment?: string
}) {
  const { item } = service
  const description = useId()
  const selected = environment ?? (registry.service && service.deployments.state !== 'loading'
    ? firstEnvironment(service, preferences.saved) : undefined)
  const bound = service.deployments.state === 'ready' && service.deployments.data.some(row =>
    row.environment === selected && row.releaseName)
  return <div className="osp-grow">
    <a className="osp-title" aria-describedby={description}
      href={servicePath(registry, item, registry.service || bound ? selected : undefined)}
      onClick={() => selected && preferences.visit(scopeOf(item, selected))}>{item.name}</a>
    <p className="osp-muted" id={description}>{item.namespace} / {item.project}{selected && ` · ${selected}`}</p>
  </div>
}

function Shortcuts({ directory, registry, summary, preferences, retry }: HomeSection) {
  const { saved, favourites, clear, remember } = preferences
  const team = entries(directory.group).find(item => item.ref === saved.team)
  const visible = summary.services.filter(service =>
    !service.item.owner?.startsWith('group:default/team-') ||
    entries(directory.group).some(group => group.ref === service.item.owner))
  const pinned = visible.filter(({ item }) => favourites.state === 'ready' && favourites.data.has(item.ref))
  const recent = saved.recent.flatMap(scope => {
    const match = visibleService(directory, scope)
    const service = visible.find(row => row.item.ref === match?.ref)
    return service && service.access.get(scope.environment) === 'allowed' &&
      (service.deployments.state === 'ready' || service.deployments.state === 'empty')
      ? [{ service, environment: scope.environment }] : []
  })
  const serviceProgress = progress(summary, directory, false)
  const recentProgress = progress(summary, directory, true)
  return <aside className="osp-stack" aria-label="Shortcuts">
    {team && <section className="osp-card osp-stack">
      <h2>Last team</h2>
      <div className="osp-row osp-between">
        <a className="osp-title" href={entityPath(team)}>{team.title}</a>
        <button type="button" className="osp-link" onClick={() => remember()}>Forget team</button>
      </div>
    </section>}
    <section className="osp-card osp-stack" aria-labelledby="osp-favourites">
      <h2 id="osp-favourites">Favourites</h2>
      <Status result={favourites} name="favourites" retry={retry} />
      <ul className="osp-list">
        {pinned.map(service => <li className="osp-row" key={service.item.ref}>
          <ServiceLink {...{ service, registry, preferences }} />
          <Favourite service={service.item} preferences={preferences} />
        </li>)}
      </ul>
      {serviceProgress ? <Status result={serviceProgress} name="services" retry={retry} />
        : !pinned.length && favourites.state === 'ready' && <p className="osp-muted">Star a service to keep it here.</p>}
    </section>
    <section className="osp-card osp-stack" aria-labelledby="osp-recent">
      <div className="osp-row osp-between">
        <h2 id="osp-recent">Recently visited</h2>
        <button type="button" className="osp-link" onClick={clear}>Clear history</button>
      </div>
      <ul className="osp-list">
        {recent.map(({ service, environment }) => <li key={service.item.ref + '/' + environment}>
          <ServiceLink {...{ service, registry, preferences, environment }} />
        </li>)}
      </ul>
      {recentProgress ? <Status result={recentProgress} name="recent destinations" retry={retry} />
        : !recent.length && <p><a href="/teams">Find your first service</a> to start a list on this browser.</p>}
    </section>
  </aside>
}

export function Home(data: PageData) {
  const { directory, preferences, retry } = data
  const { component, group } = directory
  const { saved, favourites } = preferences
  const [limit, setLimit] = useState(batch)
  const choices = useMemo(() => {
    const all = entries(component)
    const recent = saved.recent.map(scope => visibleService(directory, scope))
    const pinned = all.filter(item => favourites.state === 'ready' && favourites.data.has(item.ref))
    return [...new Set([...recent, ...pinned, ...all].filter((item): item is Entry => !!item))].slice(0, limit)
  }, [component, saved, favourites, limit])
  const summary = useServices(data, choices, 'all')
  return <main className="osp-page osp-stack">
    <header className="osp-row osp-between osp-heading">
      <div>
        <h1>Developer home</h1>
        <p className="osp-muted">Pick up a service or explore a team’s work.</p>
      </div>
      <div className="osp-row">
        <a className="osp-button osp-primary" href="/teams">Find a team</a>
        <a className="osp-button" href="/start-service">Create a service</a>
      </div>
    </header>
    <Status result={group} name="team links" retry={retry}><a href="/teams">Explore Teams</a></Status>
    <div className="osp-home">
      <div className="osp-stack">
        <Projects {...data} />
        <Deployments {...data} summary={summary} />
        {entries(component).length > limit && <div className="osp-row osp-between">
          <p className="osp-muted">Showing a selection, starting with recent and favourite services.</p>
          <button type="button" className="osp-button" onClick={() => setLimit(value => value + batch)}>Load more services</button>
        </div>}
      </div>
      <Shortcuts {...data} summary={summary} />
    </div>
  </main>
}
