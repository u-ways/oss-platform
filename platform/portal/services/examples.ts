import type { PortalContext } from '../contract'
import { appsGateway } from '../gateway'
import { safePath } from './endpoints'
import type { Endpoint } from './endpoints'
import type { Operation, Parameter } from './openapi'
import { fields, inScope } from './source'

type Route = { origin: string, prefix: string, basePath: string } | { reason: string }

export function observedRoute(
  data: unknown,
  context: PortalContext,
  endpoint: Endpoint,
  releaseName: string,
): Route {
  if (!endpoint.http || endpoint.external === false) return { reason: 'This endpoint is not external HTTP.' }
  if (!Array.isArray(data)) return { reason: 'No external route has been observed.' }
  const matches = data.map(fields).filter(item => item.endpoint === endpoint.name)
  const route = matches[0]
  if (!route) return { reason: 'No external route has been observed for this endpoint.' }
  if (matches.length !== 1) return { reason: 'More than one route matches this endpoint.' }
  if (!inScope(route, context) || route.releaseName !== releaseName ||
      (route.visibility !== undefined && route.visibility !== 'external')) {
    return { reason: 'The observed route does not match the selected service and release.' }
  }

  // Check the observed route against the rollout-service HTTPRoute template.
  // A binding's first rule can be the blocked /metrics rule, not a serving URL.
  const { scheme, suffix, port } = appsGateway
  const { host, prefix } = route
  if (typeof host !== 'string' || !/^[a-z0-9-]+\.[a-z0-9.-]+$/.test(host) ||
      host !== `${context.environment}-${context.namespace}${suffix}` ||
      route.scheme !== scheme || route.port !== port) {
    return { reason: 'The observed destination is outside the registered applications gateway.' }
  }
  if (typeof prefix !== 'string' || !/^\/[a-z0-9.-]+\/?$/.test(prefix) ||
      prefix.replace(/\/$/, '') !== `/${context.component}-${endpoint.name}`) {
    return { reason: 'The serving prefix could not be verified for this endpoint.' }
  }
  const basePath = endpoint.basePath ?? '/'
  if (!safePath(basePath) || /^\/metrics(?:\/|$)/.test(basePath)) {
    return { reason: 'The endpoint base path could not be verified.' }
  }
  return {
    origin: `${scheme}://${host}:${port}`,
    prefix: prefix.replace(/\/$/, ''), basePath: basePath.replace(/\/$/, ''),
  }
}

function sample(parameter?: Parameter) {
  if (parameter?.type === 'integer' || parameter?.type === 'number') return '1'
  if (parameter?.type === 'boolean') return 'true'
  return 'capstone'
}

function relativePath(path: string, prefix: string) {
  if (path === prefix) return '/'
  return path.startsWith(`${prefix}/`) ? path.slice(prefix.length) : path
}

type Example = { command?: string, reason?: string, internal?: boolean, changesData?: boolean }

export function example(operation: Operation, route: Route): Example {
  const internal = { reason: 'The gateway blocks the metrics path.', internal: true }
  if (/^\/metrics(?:\/|$)/.test(operation.path)) return internal
  if ('reason' in route) return { reason: route.reason }
  if (operation.restriction) return { reason: operation.restriction }
  const { prefix, origin } = route
  const pathParameters = operation.parameters.filter(param => param.location === 'path')
  const changesData = ['POST', 'PUT', 'PATCH', 'DELETE'].includes(operation.method)
  const placeholders = /\{([\w.-]+)\}/g
  // The gateway rewrites the external prefix to the endpoint's basePath.
  // Remove a declared base path only on an exact segment boundary.
  const external = relativePath(operation.path, prefix)
  const path = route.basePath && route.basePath !== prefix ? relativePath(external, route.basePath) : external
  // Use only literal safe path characters. No encoded delimiters, traversal,
  // credentials, alternate hosts, curl globbing or shell substitutions.
  if (!safePath(operation.path.replace(placeholders, 'value')) ||
      !safePath(path.replace(placeholders, 'value')) || relativePath(path, prefix) !== path) {
    return { reason: 'The operation path cannot be used safely in an example.' }
  }
  if (/^\/metrics(?:\/|$)/.test(path)) return internal
  if (!['GET', 'HEAD', 'OPTIONS', 'POST', 'PUT', 'PATCH', 'DELETE'].includes(operation.method) ||
      (operation.method === 'HEAD' && operation.jsonBody)) {
    return { reason: 'This operation cannot be represented as a safe curl example.' }
  }

  const query = new URLSearchParams()
  for (const param of operation.parameters) {
    if (param.location === 'query' && param.required) {
      query.set(param.name, changesData ? `<${param.name}>` : sample(param))
    }
  }
  const search = query.toString().replace(/%3C([\w.-]+)%3E/g, '<$1>')
  const expanded = path.replace(placeholders, (_, key: string) =>
    changesData ? `<${key}>` : sample(pathParameters.find(item => item.name === key)))
  const url = origin + prefix + expanded + (search ? `?${search}` : '')
  const parts = [operation.method === 'HEAD' ? 'curl --head' : `curl --request ${operation.method}`]
  if (operation.bearer) parts.push("--header 'Authorization: Bearer <TOKEN>'")
  if (operation.jsonBody) parts.push("--header 'Content-Type: application/json'", "--data '<JSON_BODY>'")
  parts.push(`'${url}'`)
  const command = parts.join(' \\\n  ')
  // A copied mutation needs deliberate editing, even for a public operation
  // with no body, credentials or path parameters.
  return changesData ? { command: command.replace(/^/gm, '# '), changesData } : { command }
}
