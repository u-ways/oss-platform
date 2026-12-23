import { parseDocument } from 'yaml'
import { safePath } from './endpoints'
import { fields, items } from './source'
import type { Fields } from './source'

export type Parameter = {
  name: string
  location: 'path' | 'query' | 'header' | 'cookie'
  required: boolean
  type?: string
}

export type Operation = {
  method: string
  path: string
  parameters: Parameter[]
  authentication: string
  bearer: boolean
  jsonBody: boolean
  restriction?: string
}

type Definition = { operations: Operation[], notice?: string }
const methods = ['get', 'head', 'post', 'put', 'patch', 'delete', 'options', 'trace']
const types = new Set(['string', 'integer', 'number', 'boolean', 'object', 'array'])

// Only dereference direct, local components. Do not fetch remote documents,
// interpolate examples, or follow chains of references supplied by a service.
function local(value: unknown, components: Fields, section: string): Fields {
  const object = fields(value)
  if (!('$ref' in object)) return object
  const ref = object.$ref
  const prefix = `#/components/${section}/`
  if (typeof ref !== 'string' || !ref.startsWith(prefix)) return {}
  const key = ref.slice(prefix.length)
  const entries = fields(components[section])
  return /^[\w.-]+$/.test(key) && Object.hasOwn(entries, key) ? fields(entries[key]) : {}
}

function authentication(security: unknown, components: Fields): Pick<Operation, 'authentication' | 'bearer' | 'restriction'> {
  const publicAccess = { authentication: 'Public', bearer: false }
  if (security === undefined || (Array.isArray(security) && !security.length)) return publicAccess
  const schemes = fields(components.securitySchemes)
  const labels = new Set<string>()
  let bearer = false
  for (const requirement of items(security).slice(0, 16)) {
    if (!requirement || typeof requirement !== 'object' || Array.isArray(requirement)) continue
    const entries = Object.entries(requirement)
    if (!entries.length) return { ...publicAccess, authentication: 'Optional authentication' }
    if (entries.length > 16) continue
    const names = entries.map(([key, scopes]) => {
      const scheme = local(Object.hasOwn(schemes, key) ? schemes[key] : undefined, components, 'securitySchemes')
      if (scheme.type === 'http' && typeof scheme.scheme === 'string') {
        if (scheme.scheme.toLowerCase() === 'bearer') {
          if (entries.length === 1 && Array.isArray(scopes)) bearer = true
          return 'Bearer token'
        }
        if (scheme.scheme.toLowerCase() === 'basic') return 'Basic authentication'
      }
      if (scheme.type === 'apiKey') return 'API key'
      if (scheme.type === 'oauth2') return 'OAuth 2.0'
      if (scheme.type === 'openIdConnect') return 'OpenID Connect'
      return 'Unverified authentication'
    })
    labels.add(names.join(' and '))
  }
  return {
    authentication: [...labels].join(' or ') || 'Unverified authentication', bearer,
    restriction: bearer ? undefined : 'Review the authentication requirements in the API definition.',
  }
}

function parameters(path: Fields, operation: Fields, components: Fields) {
  const found = new Map<string, Parameter>()
  let restriction: string | undefined
  for (const group of [path.parameters, operation.parameters]) {
    if (group !== undefined && !Array.isArray(group)) restriction = 'The parameters could not be verified.'
    if (items(group).length > 32) {
      restriction = 'There are too many parameters to preview.'
      continue
    }
    for (const param of items(group)) {
      const entry = local(param, components, 'parameters')
      const location = entry.in
      if (typeof entry.name !== 'string' || !/^[a-zA-Z0-9_.-]{1,100}$/.test(entry.name) ||
          (location !== 'path' && location !== 'query' && location !== 'header' && location !== 'cookie')) {
        restriction = 'A parameter could not be resolved locally.'
        continue
      }
      const schema = local(entry.schema, components, 'schemas')
      if ('$ref' in fields(entry.schema) && (!Object.keys(schema).length || '$ref' in schema)) {
        restriction = 'A parameter type could not be resolved locally.'
      }
      const type = schema.type
      const required = location === 'path' || entry.required === true
      found.set(`${location}:${entry.name}`, {
        name: entry.name, location, required, type: typeof type === 'string' && types.has(type) ? type : undefined,
      })
    }
  }
  const parameters = [...found.values()]
  if (parameters.some(p => p.required && (p.location === 'header' || p.location === 'cookie' ||
    p.type === 'array' || p.type === 'object'))) restriction = 'Supply the required parameters in your own client.'
  return { parameters, restriction }
}

function operationFor(doc: Fields, path: string, item: Fields, method: string, operation: Fields): Operation {
  const components = fields(doc.components)
  const auth = authentication('security' in operation ? operation.security : doc.security, components)
  const params = parameters(item, operation, components)
  const body = local(operation.requestBody, components, 'requestBodies')
  const jsonBody = Object.hasOwn(fields(body.content), 'application/json')
  const unknownBody = operation.requestBody !== undefined && !jsonBody && body.required !== false
  let restriction = auth.restriction ?? params.restriction
  if (unknownBody) restriction = 'Review the request body format in the API definition.'
  if ('$ref' in item || '$ref' in operation) restriction = 'The operation could not be verified locally.'
  return {
    method: method.toUpperCase(), path, parameters: params.parameters,
    authentication: auth.authentication, bearer: auth.bearer, jsonBody, restriction,
  }
}

// OpenAPI can arrive as YAML or JSON. Keep parsing local and bounded, with no
// aliases, custom tags, duplicate keys or parser errors in the rendered page.
export function definition(content: string): Definition {
  if (content.length > 512 * 1024) return { operations: [], notice: 'This definition is too large to preview.' }
  try {
    const parsed = parseDocument(content, {
      schema: 'core', logLevel: 'silent', prettyErrors: false, resolveKnownTags: false,
    })
    if (parsed.errors.length || parsed.warnings.length) throw new Error()
    const doc = fields(parsed.toJS({ maxAliasCount: 0 }))
    if (typeof doc.openapi !== 'string' || !/^3\.[01]\.\d+$/.test(doc.openapi)) {
      return { operations: [], notice: 'The preview supports OpenAPI 3.0 and 3.1 definitions.' }
    }
    const operations: Operation[] = []
    let skipped = false
    for (const [path, value] of Object.entries(fields(doc.paths))) {
      const item = fields(value)
      if (path.length > 512 || !safePath(path.replace(/\{[\w.-]+\}/g, 'value')) || '$ref' in item) {
        skipped = true
        continue
      }
      for (const method of methods) {
        if (!Object.hasOwn(item, method)) continue
        const operation = item[method]
        if (!operation || typeof operation !== 'object' || Array.isArray(operation) || operations.length >= 200) {
          skipped = true
          continue
        }
        operations.push(operationFor(doc, path, item, method, fields(operation)))
      }
    }
    const notice = skipped ? 'Some operations could not be previewed.'
      : !operations.length ? 'No operations are listed in this definition.' : undefined
    return { operations, notice }
  } catch {
    return { operations: [], notice: 'The OpenAPI definition could not be read safely.' }
  }
}
