import { test } from 'node:test'
import assert from 'node:assert/strict'
import { restore } from '../../platform/portal/personal'
import { scope, partner } from './example'

test('restoring recent visits projects only bounded, valid references', () => {
  const team = 'group:default/team-payments'
  const saved = restore({ team, recent: [{ ...scope, status: 'private' }, scope, partner, { ...partner, project: '../other' },
    { ...scope, environment: 'production?token' }, { ...scope, environment: 'sixth' }], token: 'private' })
  assert.deepEqual(saved, { team, recent: [scope, partner] })
  for (const invalid of [null, '', { recent: false }, { team: 'group:other/team-payments' },
    { team: 'group:default/team-payments?x', recent: [{ environment: scope.environment }] }]) {
    assert.deepEqual(restore(invalid), { recent: [] })
  }
})
