import { useEffect, useId, useRef, useState } from 'react'
import { destination, EvidenceLinks, ReleaseLink, When } from './evidence'
import type { ViewProps } from './evidence'
import { relationships } from './relationships'
import type { Resource } from './resources'

function label(node: Resource) {
  return node.kind + ' ' + node.name
}

function Inspector(props: ViewProps & { resource: Resource, close: () => void }) {
  const { resource, data, close } = props
  const panel = useRef<HTMLElement>(null)
  const id = useId()
  const diagnostics = destination(props, 'diagnostics')
  const warnings = data.warnings.filter(item => item.uid === resource.uid)
  useEffect(() => { panel.current?.focus() }, [resource.uid])
  return <section ref={panel} tabIndex={-1} aria-labelledby={id} className="osp-card osp-stack"
    onKeyDown={event => { if (event.key === 'Escape') close() }}>
    <h3 id={id}>{label(resource)} diagnostics</h3>
    <div>Runtime namespace · {resource.namespace}</div>
    {resource.ports.length > 0 && <div>Service ports · {resource.ports.join(', ')}</div>}
    {resource.ready !== undefined && <div>{resource.ready} ready</div>}
    {warnings.length ? <ul>{warnings.map((item, index) =>
      <li key={index}>{item.reason} × {item.count} <When at={item.at} /></li>)}</ul> :
      <p>{data.pending?.includes('events') ? 'Checking resource events…' :
        data.eventCoverage?.has(resource.uid) ? 'No matching warnings in the returned events.' :
        'No event evidence available for this resource.'}</p>}
    <EvidenceLinks {...props} resource={label(resource)} />
    <div className="osp-row">
      {diagnostics && <a href={diagnostics}>Open service diagnostics</a>}
      <button type="button" className="osp-button" onClick={close}>Back to relationships</button>
    </div>
  </section>
}

export function ArchitectureView(props: ViewProps) {
  const { context, data } = props
  const { component, workload } = data
  const links = relationships(data, context)
  const id = useId()
  const [selection, select] = useState<{ resource: Resource, trigger: HTMLButtonElement }>()
  const owner = component?.owner && destination(props, 'owner')
  function inspect(resource: Resource) {
    return <button type="button" className="osp-button" onClick={event =>
      select({ resource, trigger: event.currentTarget })}>Inspect {label(resource)}</button>
  }
  function close() {
    selection?.trigger.focus()
    select(undefined)
  }

  return <>
    <section className="osp-card osp-stack">
      <h2>Architecture</h2>
      <ReleaseLink {...props} />
      <p>Follow a declared endpoint or inspect a runtime reference. A configured route cannot prove a call.</p>
    </section>
    <div className="osp-grid">
      <section className="osp-card osp-stack">
        <h3>Declared</h3>
        <details>
          <summary>{context.component} · project {context.project}</summary>
          <p>Component · <code>spec.owner.projectName</code></p>
          {component?.owner && <p>Owner · {owner ? <a href={owner}>{component.owner}</a> : component.owner}
            <br />Component · <code>backstage.io/owner</code></p>}
        </details>
        {workload ? <>
          {workload.endpoints.map(endpoint => <details key={endpoint.name}>
            <summary>{endpoint.name} · {endpoint.protocol} port {endpoint.port}</summary>
            <p>Workload {workload.name} · <code>spec.endpoints.{endpoint.name}</code></p>
            {links.map((link, index) => link.source.kind === 'HTTPRoute' && link.source.endpoint === endpoint.name &&
              <p key={index}><a href={'#' + id + index}>Follow {label(link.source)} to {link.target}</a></p>)}
            {!data.pending?.includes('tree') &&
              !links.some(link => link.source.kind === 'HTTPRoute' && link.source.endpoint === endpoint.name) &&
              <p>No runtime backend verified for this endpoint.</p>}
          </details>)}
          {workload.connections.map((item, index) => <details key={'endpoint' + index}>
            <summary>Uses {item.project} / {item.component} / {item.endpoint}</summary>
            <p>Workload {workload.name} · <code>spec.dependencies.endpoints</code></p>
          </details>)}
          {workload.resources.map((ref, index) => <details key={'resource' + index}>
            <summary>Uses resource {ref}</summary>
            <p>Workload {workload.name} · <code>spec.dependencies.resources</code></p>
          </details>)}
          {!workload.endpoints.length && !workload.connections.length && !workload.resources.length &&
            <p>No endpoint or dependency declarations were visible.</p>}
        </> : <p>{data.pending?.includes('workload') ? 'Checking declarations…' : 'Workload declarations are unavailable.'}</p>}
      </section>
      <section className="osp-card osp-stack">
        <h3>Observed</h3>
        {links.length ? links.map((link, index) => <div key={link.source.uid + index}>
          <details>
            <summary id={id + index}>{label(link.source)} → {link.target}</summary>
            <p>Resource tree · <code>{link.field}</code></p>
            {link.source.endpoint && <p>Endpoint label · {link.source.endpoint}</p>}
            <div className="osp-row">
              {link.resource && inspect(link.resource)}
              {inspect(link.source)}
            </div>
            {!link.resource && <p>No unique target was visible in this runtime namespace.</p>}
          </details>
          {link.difference && <p><strong>Different target</strong> · {link.difference}</p>}
        </div>) : <p>{data.pending?.includes('tree') ? 'Checking runtime references…' :
          'No runtime references could be verified. Check the resource tree for this environment.'}</p>}
      </section>
    </div>
    {selection && <Inspector {...props} resource={selection.resource} close={close} />}
  </>
}
