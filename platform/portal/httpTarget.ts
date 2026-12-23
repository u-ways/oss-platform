// Shared with the pinned Swagger widget. Only modify the parsed copy for
// Try Out. Definition keeps the complete original contract.
type Document = Record<string, unknown>
function record(value: unknown): value is Document {
  return !!value && typeof value === 'object' && !Array.isArray(value)
}

export function pinOpenApi(doc: unknown, target: string): string | undefined {
  if (!record(doc) || !record(doc.paths)) return
  if (doc.swagger === '2.0' && doc.openapi === undefined) {
    const url = new URL(target)
    doc.host = url.host
    doc.basePath = url.pathname
    doc.schemes = [url.protocol.slice(0, -1)]
  } else if (typeof doc.openapi === 'string' && /^3\.\d+\.\d+$/.test(doc.openapi) && doc.swagger === undefined) {
    doc.servers = [{ url: target }]
  } else return

  // The console supplies header authentication. A contract cannot provide
  // an OAuth token URL, an OpenID discovery service or a remote definition.
  delete doc.securityDefinitions
  if (record(doc.components)) delete doc.components.securitySchemes
  return JSON.stringify(doc, (key, value) => {
    if ((key === '$ref' || key === '$dynamicRef') && typeof value === 'string' && !value.startsWith('#')) {
      throw new Error('Try Out needs a self-contained definition.')
    }
    // Path and operation servers take precedence over the root, including
    // those in local references. Keep schema properties named "servers".
    if (key === 'servers' && Array.isArray(value) && value !== doc.servers) return undefined
    if (key === 'schemes' && Array.isArray(value) && value !== doc.schemes) return undefined
    return value
  })
}

export type SwaggerRequest = { url: string, headers?: Record<string, string> }

// Check the final URL after Swagger expands parameters, before attaching
// developer-provided authentication. Fetch must never follow a redirect.
export function developmentRequest(request: SwaggerRequest, target: string, headers: Record<string, string>) {
  const url = new URL(request.url)
  const base = new URL(target)
  const path = url.pathname.slice(base.pathname.length)
  if (url.origin !== base.origin || url.username || url.password || url.hash ||
      !(url.pathname === base.pathname || url.pathname.startsWith(base.pathname + '/')) ||
      /%2f|%5c|%25|%2e|\/\//i.test(path) || /^\/metrics(?:\/|$)/.test(path)) {
    throw new Error('Try Out can only call this development endpoint.')
  }
  return {
    ...request, url: url.href, headers: { ...request.headers, ...headers },
    redirect: 'error' as const, credentials: 'omit' as const,
  }
}
