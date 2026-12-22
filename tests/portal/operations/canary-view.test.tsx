import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import type { PortalProps } from '../../../platform/portal/contract'
import { CanaryView } from '../../../platform/portal/operations/CanaryView'
import { investigate } from '../../../platform/portal/operations/read'
import { development, developmentTree, reader, ready, releaseName, responses, scope, tree } from './fixtures'
import { parked, pausedTree } from './production'

export async function canaryHtml(value: unknown, context = scope, service?: string) {
  const { host } = reader(responses({ tree: ready(value) }, context.environment))
  host.href = (view, selection) => {
    assert.deepEqual(selection, context)
    return view === 'service' ? service : undefined
  }
  const props: PortalProps = { context, host, view: 'canary' }
  const data = await investigate(props, new AbortController().signal)
  assert.ok(data)
  return renderToStaticMarkup(<CanaryView {...props} data={data} />)
}

test('shows evidence by revision, explains the parked Deployment and has no rollout controls', async () => {
  const html = await canaryHtml(pausedTree(), scope, '/release?environment=production')
  assert.match(html, /Waiting for promotion/)
  assert.match(html, /Step 2 of 6/)
  assert.match(html, /25% candidate/)
  assert.match(html, /3 ready/)
  assert.match(html, /1 ready/)
  assert.match(html, /Traffic share unknown/)
  assert.match(html, /parked at zero/)
  assert.match(html, /href="\/release\?environment=production"/)
  assert.doesNotMatch(html, /<button|<form/)
})

test('unknown rollout leaves a readable release without the service module', async () => {
  const html = await canaryHtml(tree([parked]))
  assert.ok(html.includes(releaseName))
  assert.match(html, /Rollout health unknown/)
  assert.doesNotMatch(html, /<a |Healthy|Suspended/)
})

test('development only shows its Deployment', async () => {
  const html = await canaryHtml(developmentTree([]), development)
  assert.match(html, /1 of 1 ready/)
  assert.doesNotMatch(html, /canary|Rollout|parked|traffic/i)
})
