import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import { HttpDefinition, httpDescription } from '../../platform/portal/HttpDefinition'
import { httpContract } from '../../platform/portal/httpContract'

const apiPath = '/catalog/team-payments/api/payments-osp-smoke-api-http'
const source = `openapi: 3.1.0
info:
  version: 1.2.3
  description: A small greeting service.
security:
  - apiToken: []
components:
  securitySchemes:
    apiToken: {type: http, scheme: bearer}
  parameters:
    recipient: {in: path, name: name, schema: {type: string, minLength: 1}}
  schemas:
    Greeting:
      type: object
      required: [message]
      properties:
        message: {type: string, maxLength: 30, description: Text to display}
  responses:
    Greeting:
      description: Greeting created
      content:
        application/json:
          schema: {$ref: '#/components/schemas/Greeting'}
          example: {message: Hello}
paths:
  /greetings/{name}:
    parameters:
      - {$ref: '#/components/parameters/recipient'}
      - {in: query, name: locale, schema: {type: string}}
    post:
      summary: Create a greeting
      parameters:
        - {in: query, name: locale, required: true, schema: {type: string, enum: [en, fr]}, example: en}
      requestBody:
        required: true
        content:
          application/json:
            schema: {$ref: '#/components/schemas/Greeting'}
      responses:
        '201': {$ref: '#/components/responses/Greeting'}
        '400': {description: Invalid input}
  /health:
    get:
      summary: Health
      security: []
      responses:
        '200': {description: Ready}
`

test('OpenAPI Definition shows the registered operations with source and a separate development link', () => {
  assert.equal(httpDescription(source), 'A small greeting service.')
  const markup = renderToStaticMarkup(<HttpDefinition source={source} apiPath={apiPath} />)
  const [preview, original] = markup.split('<summary>View source</summary>')
  assert.match(preview, /OpenAPI definition/)
  assert.match(preview, /osp-method-post.*\/greetings\/\{name\}.*Create a greeting/)
  assert.match(preview, /osp-method-get.*\/health/)
  assert.match(preview, /Contract v1.2.3/)
  assert.ok(preview.includes(`href="${apiPath}/try-out">Try out in development`))
  assert.doesNotMatch(preview, /A small greeting service|<form|<input|<button|<details[^>]* open/)
  assert.match(original, /A small greeting service/)
  assert.match(original, /Copy source/)
})

test('local request and response shapes, examples and operation overrides use the registered contract', () => {
  const doc = httpContract(source)!
  const [post, health] = doc.operations.map(operation => operation.inspect())
  assert.equal(post.auth, 'Bearer token')
  assert.equal(health.auth, 'Public')
  assert.deepEqual(post.inputs.map(input => [input.location, input.name, input.type, input.required]), [
    ['path', 'name', 'string · Min length 1', true], ['query', 'locale', 'string · en, fr', true],
  ])
  assert.equal(post.inputs[1].sample, '"en"')
  assert.equal(post.body?.required, true)
  assert.deepEqual(post.body?.content?.properties, [{
    name: 'message', type: 'string · Max length 30', required: true, description: 'Text to display',
  }])
  assert.deepEqual(post.responses.map(response => [response.code, response.description]),
    [['201', 'Greeting created'], ['400', 'Invalid input']])
  assert.deepEqual(JSON.parse(post.responses[0].content!.sample!), { message: 'Hello' })
  assert.equal(post.responses[1].content, undefined)
})

test('JSON, repeated references and external pointers produce inert text or a source fallback', () => {
  const remote = { $ref: 'https://example.invalid/component' }
  const cycle = { $ref: '#/components/responses/Loop' }
  const doc = JSON.stringify({
    openapi: '3.0.3', components: { responses: { Loop: cycle } },
    paths: { '/test': { get: {
      summary: '<img src="bad">', parameters: [remote], responses: { 200: remote, default: cycle },
    } } },
  })
  const view = httpContract(doc)!.operations[0].inspect()
  assert.equal(view.incomplete, true)
  assert.deepEqual(view.responses.map(item => item.description), ['See source', 'See source'])
  const html = renderToStaticMarkup(<HttpDefinition source={doc} apiPath={apiPath} />)
  assert.doesNotMatch(html, /<img|href="https:/)
  assert.match(html, /&lt;img/)
})

test('unreadable, unsupported and oversized contracts keep the exact source open for copying', () => {
  for (const raw of [
    'openapi: [', 'openapi: 4.0.0', 'openapi: 3.1.0\npaths: &list {}\ncopy: *list',
    'openapi: 3.0.1\nopenapi: 3.0.2', source + ' '.repeat(512 * 1024),
  ]) {
    assert.equal(httpContract(raw), undefined)
    assert.equal(httpDescription(raw), undefined)
    const html = renderToStaticMarkup(<HttpDefinition source={raw} apiPath={apiPath} />)
    assert.match(html, /osp-message-source" open=""/)
    assert.ok(html.includes(renderToStaticMarkup(<code>{raw}</code>)))
    assert.match(html, /Copy source/)
  }
})
