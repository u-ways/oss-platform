// Only the pinned OpenChoreo HTTP responses are fixtures. Use the rendered CRs.
const originalFetch = global.fetch
function serveRegistrations(items) {
  const requests = new Set()
  global.fetch = async (request, options) => {
    const url = new URL(request.url || request)
    if (url.origin === 'http://127.0.0.1:7007') return originalFetch(request, options)
    assert.equal(url.origin, 'https://openchoreo.invalid')
    assert.equal(request.method, 'GET')
    const [, , , , namespace, resource] = url.pathname.split('/')
    const project = namespace?.slice(5)
    const local = items.filter(item => item.metadata.namespace === namespace)
    const rows = url.pathname === '/api/v1/namespaces' ? ['team-platform', 'team-payments'].map(name => ({ metadata: { name } }))
      : resource === 'projects' ? [{ metadata: { name: project, namespace,
        annotations: { 'backstage.io/owner': `group:default/${namespace}` } } }]
      : resource === 'components' ? local.filter(item => item.kind === 'Component')
      : resource === 'workloads' ? local.filter(item => item.kind === 'Workload' &&
        item.spec.owner.componentName === url.searchParams.get('component')) : []
    requests.add(resource)
    return Response.json({ items: rows, pagination: {} })
  }
  return requests
}
