import assert from 'node:assert/strict'
import { test } from 'node:test'
import { definitionChanges, endpoints } from '../../../platform/portal/services/endpoints'
import { changedSettings, configurationChanges } from '../../../platform/portal/services/settings'

test('compare endpoint definitions by name, including changed documents of the same type', () => {
  const plain = endpoints({ http: { type: 'HTTP' } })
  const document = { type: 'HTTP', schema: { type: 'openapi', content: '{"paths":{}}' } }
  const withSchema = endpoints({ http: document })
  const edited = endpoints({ http: { ...document, schema: { type: 'openapi', content: '{"paths":{"/new":{}}}' } } })
  assert.deepEqual(definitionChanges(plain, withSchema), ['http · OpenAPI definition added'])
  assert.deepEqual(definitionChanges(withSchema, plain), ['http · OpenAPI definition removed'])
  assert.deepEqual(definitionChanges(withSchema, edited), ['http · Definition changed'])
  assert.deepEqual(definitionChanges(withSchema, withSchema), ['API definitions unchanged'])
  assert.deepEqual(definitionChanges(undefined, plain), ['API comparison unavailable'])
})

test('configuration changes must match the other bound release and contain only setting names', () => {
  const prod = { release: 'release-one', changes: configurationChanges(undefined) }
  const dev = (settings: unknown, releaseName = 'release-one') => ({
    release: 'release-two',
    changes: configurationChanges({ production: { releaseName, settings, extra: 'MUST_NOT_LEAK' } }),
  })
  const compare = (values: unknown, release?: string) =>
    changedSettings(prod, 'production', dev(values, release), 'development')
  assert.deepEqual(compare(['LIMIT', 'COLOUR', 'LIMIT']), ['COLOUR', 'LIMIT'])
  assert.deepEqual(compare([]), [])
  assert.equal(compare(['COLOUR'], 'release-old'), undefined)
  for (const invalid of [['COLOUR=hidden'], ['nested.value'], [{ name: 'KEY', value: 'hidden' }], undefined]) {
    assert.equal(compare(invalid), undefined)
  }
  const reverse = { ...prod, changes: configurationChanges({
    development: { releaseName: 'release-two', settings: ['COLOUR'] },
  }) }
  assert.equal(changedSettings(reverse, 'production', dev([]), 'development'), undefined)
  assert.deepEqual(changedSettings(reverse, 'production', dev(undefined), 'development'), ['COLOUR'])
})
