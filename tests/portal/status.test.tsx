import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import type { Reading } from '../../platform/portal/access'
import { Status } from '../../platform/portal/session'
import { observedAt } from './example'

test('stale, unavailable, denied, loading and empty sections have distinct, actionable status text', () => {
  const message = (result: Reading<unknown>) =>
    renderToStaticMarkup(<Status result={result} name="projects" retry={() => {}}><a href="/teams">Find a team</a></Status>)
  const stale = message({ state: 'stale', data: ['PRIVATE_MARKER'], observedAt })
  assert.match(stale, /Stale projects.*Last observed.*2026-03-20T08:40:00Z.*Try again/)
  assert.doesNotMatch(stale, /PRIVATE_MARKER/)
  assert.match(message({ state: 'loading' }), /Loading projects/)
  assert.match(message({ state: 'denied' }), /Access denied.*Check your team access.*Try again/)
  assert.match(message({ state: 'unavailable' }), /source is unavailable.*Try again/)
  assert.match(message({ state: 'empty' }), /Find a team/)
})
