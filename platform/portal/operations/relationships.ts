import type { PortalContext } from '../contract'
import { choice, count, fields, name, one, records } from './fields'
import type { Investigation } from './read'
import { ownedBy } from './resources'
import type { Resource } from './resources'

export function workloadOf(data: unknown, scope: PortalContext) {
  const raw = fields(data)
  const metadata = fields(raw.metadata)
  const spec = fields(raw.spec)
  const workload = name(metadata.name)
  if ((raw.kind && raw.kind !== 'Workload') || !workload || metadata.namespace !== scope.namespace ||
      !ownedBy(spec, scope)) return undefined

  const endpoints = Object.entries(fields(spec.endpoints)).flatMap(([key, value]) => {
    const endpoint = fields(value)
    const protocol = choice(endpoint.type, ['HTTP', 'gRPC', 'GraphQL', 'Websocket', 'TCP', 'UDP'])
    const port = count(endpoint.port)
    if (!name(key) || !protocol || !port || port > 65535) return []
    return [{ name: key, protocol, port }]
  })
  const dependencies = fields(spec.dependencies)
  const connections = records(dependencies.endpoints).flatMap(item => {
    const project = name(item.project === '' ? scope.project : item.project ?? scope.project)
    const component = name(item.component)
    const endpoint = name(item.name)
    return project && component && endpoint ? [{ project, component, endpoint }] : []
  })
  const resources = records(dependencies.resources).flatMap(item => {
    const ref = name(item.ref)
    return ref ? [ref] : []
  })
  return { name: workload, endpoints, connections, resources }
}

export type Relationship = {
  source: Resource
  field: 'spec.rules[].backendRefs' | 'spec.workloadRef'
  target: string
  resource?: Resource
  difference?: string
}

export function relationships(data: Investigation, context: PortalContext) {
  const links: Relationship[] = []
  const nodes = data.resources
  for (const source of nodes) {
    if (source.kind === 'Rollout' && source.workload) {
      const resource = one(nodes.filter(node => node.kind === 'Deployment' &&
        node.namespace === source.namespace && node.name === source.workload))
      links.push({
        source, field: 'spec.workloadRef', target: 'Deployment ' + source.workload, resource,
      })
    }
    if (source.kind !== 'HTTPRoute') continue
    for (const backend of source.backends) {
      const resource = one(nodes.filter(node => node.kind === 'Service' &&
        backend.namespace === source.namespace && node.namespace === backend.namespace && node.name === backend.name))
      const endpoint = data.workload?.endpoints.find(item => item.name === source.endpoint)
      const service = 'Service ' + backend.name + (backend.port ? ' · port ' + backend.port : '')
      let difference: string | undefined
      if (backend.namespace !== source.namespace) {
        difference = 'The backend is in a different runtime namespace.'
      } else if (endpoint && data.component?.rolloutService && backend.name !== context.component) {
        difference = 'This type expects Service ' + context.component + ' for endpoint ' + endpoint.name + '.'
      } else if (endpoint && backend.port && endpoint.port !== backend.port) {
        difference = 'The Workload declares port ' + endpoint.port + ' for ' + endpoint.name + '.'
      } else if (resource?.ports.length && backend.port && !resource.ports.includes(backend.port)) {
        difference = 'The observed Service does not list this port.'
      }
      links.push({ source, field: 'spec.rules[].backendRefs', target: service, resource, difference })
    }
  }
  return links
}
