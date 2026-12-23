import { isAlias, parseDocument, visit } from 'yaml'
import { array, fields, type Fields } from './access'

function read(source: string) {
  if (source.length > 512 * 1024) return
  try {
    const parsed = parseDocument(source, {
      schema: 'core', logLevel: 'silent', prettyErrors: false, resolveKnownTags: false,
    })
    if (parsed.errors.length || parsed.warnings.length) return
    visit(parsed, (_, node, path) => {
      if (isAlias(node) || path.length > 96) throw new Error()
    })
    const doc = fields(parsed.toJS({ maxAliasCount: 0 }))
    if (typeof doc.openapi === 'string' && /^3\.[01]\.\d+$/.test(doc.openapi)) return doc
  } catch {
    // The original document stays available even when it cannot be previewed.
  }
  return undefined
}

function text(value: unknown, limit = 200) {
  if (typeof value !== 'string' || !value.trim()) return
  const line = value.trim().replace(/\s+/g, ' ')
  return line.length > limit ? line.slice(0, limit - 1) + '…' : line
}

export function httpDescription(source: string) {
  return text(fields(read(source)?.info).description, 280)
}

// Follow a single named component of the expected kind. No URI loader,
// arbitrary pointer traversal or recursive expansion of linked schemas.
function local(components: Fields, kind: string, raw: unknown): Fields {
  const value = fields(raw)
  if (!('$ref' in value)) return value
  const match = typeof value.$ref === 'string' && value.$ref.match(/^#\/components\/(\w+)\/([\w.-]{1,128})$/)
  const group = fields(components[kind])
  if (!match || match[1] !== kind || !Object.hasOwn(group, match[2])) return {}
  const target = fields(group[match[2]])
  return '$ref' in target ? {} : target
}

function authentication(components: Fields, security: unknown) {
  if (security === undefined || Array.isArray(security) && !security.length) return 'Public'
  const schemes = fields(components.securitySchemes)
  const alternatives: string[] = []
  if (!Array.isArray(security) || security.length > 12) return 'See source'
  for (const requirement of security) {
    if (!requirement || typeof requirement !== 'object' || Array.isArray(requirement)) return 'See source'
    const names = Object.keys(requirement)
    if (!names.length) return 'Optional'
    if (names.length > 8) return 'See source'
    alternatives.push(names.map(name => {
      const scheme = local(components, 'securitySchemes', Object.hasOwn(schemes, name) ? schemes[name] : undefined)
      if (scheme.type === 'http' && text(scheme.scheme)?.toLowerCase() === 'bearer') return 'Bearer token'
      if (scheme.type === 'http' && text(scheme.scheme)?.toLowerCase() === 'basic') return 'Basic authentication'
      if (scheme.type === 'apiKey') return 'API key'
      if (scheme.type === 'oauth2') return 'OAuth 2.0'
      if (scheme.type === 'openIdConnect') return 'OpenID Connect'
      return text(name, 60) ?? 'See source'
    }).join(' and '))
  }
  return alternatives.join(' or ')
}

function shape(schema: Fields) {
  const type = text(schema.type, 40) ?? array(schema.type).slice(0, 4).map(value => text(value, 40)).filter(Boolean).join(' or ')
  const constraints = [type, text(schema.format, 40)]
  for (const [key, label] of [['minLength', 'Min length'], ['maxLength', 'Max length'], ['minimum', 'Min'], ['maximum', 'Max']]) {
    if (typeof schema[key] === 'number') constraints.push(`${label} ${schema[key]}`)
  }
  if (text(schema.pattern)) constraints.push(`Pattern ${text(schema.pattern)}`)
  const choices = array(schema.enum).slice(0, 8).filter(value => ['number', 'boolean', 'string'].includes(typeof value))
  if (choices.length) constraints.push(text(choices.join(', ')))
  return constraints.filter(Boolean).join(' · ') || 'See source'
}

function example(value: unknown) {
  if (value === undefined) return
  try {
    if (JSON.stringify(value).length > 1500) return
    const sample = JSON.stringify(value, null, 2)
    if (sample.length <= 1500) return sample
  } catch { /* Deep examples stay in the source. */ }
  return undefined
}

function payload(components: Fields, item: Fields) {
  const media = fields(item.content)
  const format = Object.hasOwn(media, 'application/json') ? 'application/json' : Object.keys(media)[0]
  if (!format) return
  const content = fields(media[format])
  const schema = local(components, 'schemas', content.schema)
  const named = local(components, 'examples', Object.values(fields(content.examples))[0])
  const sample = example(content.example ?? named.value ?? schema.example ?? array(schema.examples)[0])
  const required = new Set(array(schema.required))
  const properties = Object.entries(fields(schema.properties)).slice(0, 16).map(([name, raw]) => {
    const field = local(components, 'schemas', raw)
    return { name: text(name, 80), required: required.has(name), type: shape(field), description: text(field.description) }
  })
  return { format: text(format, 80), type: shape(schema), properties, sample }
}

function details(components: Fields, item: Fields, operation: Fields) {
  const parameters = new Map<string, Fields>()
  let incomplete = array(item.parameters).length > 32 || array(operation.parameters).length > 32
  for (const raw of [...array(item.parameters).slice(0, 32), ...array(operation.parameters).slice(0, 32)]) {
    const param = local(components, 'parameters', raw)
    const name = text(param.name, 80)
    const location = text(param.in, 20)
    if (name && location) parameters.set(`${location}:${name}`, param)
    else incomplete = true
  }
  const inputs = [...parameters.values()].map(param => {
    const schema = local(components, 'schemas', param.schema)
    return {
      name: text(param.name, 80), location: text(param.in, 20), type: shape(schema),
      required: param.in === 'path' || param.required === true, description: text(param.description),
      sample: example(param.example ?? schema.example ?? array(schema.examples)[0]),
    }
  })
  const body = local(components, 'requestBodies', operation.requestBody)
  const responses = Object.entries(fields(operation.responses)).filter(([code]) => /^(?:[1-5](?:\d{2}|XX)|default)$/.test(code))
    .slice(0, 16).map(([code, raw]) => {
      const response = local(components, 'responses', raw)
      return { code, description: text(response.description) ?? 'See source', content: payload(components, response) }
    })
  return {
    inputs, responses, incomplete,
    body: operation.requestBody === undefined ? undefined :
      { required: body.required === true, description: text(body.description), content: payload(components, body) },
  }
}

const methods = ['get', 'post', 'put', 'delete', 'patch', 'head', 'options', 'trace']

export function httpContract(source: string) {
  const doc = read(source)
  if (!doc) return
  const components = fields(doc.components)
  const operations = []
  for (const [path, value] of Object.entries(fields(doc.paths))) {
    if (!path.startsWith('/') || path.length > 512) continue
    const item = local(components, 'pathItems', value)
    for (const method of methods) {
      if (!Object.hasOwn(item, method)) continue
      const operation = fields(item[method])
      if (!Object.keys(operation).length || '$ref' in operation) continue
      operations.push({
        path, method: method.toUpperCase(), summary: text(operation.summary) ?? text(operation.operationId),
        // Expand a shared schema only when the reader opens its operation.
        inspect: () => ({
          auth: authentication(components, 'security' in operation ? operation.security : doc.security),
          ...details(components, item, operation),
        }),
      })
      if (operations.length > 200) return
    }
  }
  return { format: text(doc.openapi), version: text(fields(doc.info).version, 60), operations }
}

export type HttpPayload = ReturnType<typeof payload>
export type HttpOperation = NonNullable<ReturnType<typeof httpContract>>['operations'][number]
