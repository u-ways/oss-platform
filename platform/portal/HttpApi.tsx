import { entries, entry, providedBy, type Entry } from './catalogue'
import { fields } from './access'
import { HttpDefinition, httpDescription } from './HttpDefinition'
import { entityPath } from './routes'
import { Status, type PageData } from './session'
import { Shortcuts } from './work'

// The native entity supplies the registered definition. Confirm it is still
// visible to this caller. No access to a release or deployment is required.
export function HttpApi(props: PageData & { entity: unknown, definition: boolean }) {
  const { directory, entity, definition, retry } = props
  const selected = entry(entity, 'api')
  const api = entries(directory.api).find(row => row.ref === selected?.ref)
  if (!api || directory.api.state !== 'ready') {
    return <Status result={directory.api.state === 'ready' ? { state: 'empty' } : directory.api}
      name="this API" retry={retry} />
  }

  const source = fields(fields(entity).spec).definition
  const document = typeof source === 'string' ? source : ''
  const path = entityPath(api)
  if (definition) return <HttpDefinition source={document} apiPath={path} />

  const owner = entries(directory.group).find(team => team.ref === api.owner)
  const components = entries(directory.component)
  const providers = components.filter(service => providedBy(api, service))
  const consumers = components.filter(service => service.consumes?.includes(api.ref))
  const description = httpDescription(document) ?? api.description
  function links(rows: Entry[], empty: string) {
    if (directory.component.state === 'loading') return 'Checking…'
    if (directory.component.state !== 'ready') return 'Unavailable'
    return rows.length ? rows.map(row =>
      <div key={row.ref}><a href={entityPath(row)}>{row.name}</a></div>) : empty
  }

  return <section className="osp-page osp-stack" aria-label="HTTP API overview">
    <div className="osp-card osp-stack">
      <h2>About this API</h2>
      {description && <p>{description}</p>}
      <dl className="osp-message-roles">
        <div><dt>Owner</dt><dd>{owner ? <a href={entityPath(owner)}>{owner.title}</a> : 'Unavailable'}</dd></div>
        <div><dt>Provided by</dt><dd>{links(providers, 'Unavailable')}</dd></div>
        <div><dt>Consumers</dt><dd>{links(consumers, 'None listed')}</dd></div>
      </dl>
      <div className="osp-row">
        <a className="osp-button" href={path + '/definition'}>View definition</a>
        <a className="osp-button osp-primary" href={path + '/try-out'}>Try out in development</a>
      </div>
    </div>
    <Shortcuts {...props} entity={api} />
  </section>
}
