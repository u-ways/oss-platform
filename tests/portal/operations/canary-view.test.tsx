import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import type { PortalProps, PortalResult } from '../../../platform/portal/contract'
import { CanaryView } from '../../../platform/portal/operations/CanaryView'
import { investigate } from '../../../platform/portal/operations/read'
import { binding, development, developmentTree, node, reader, ready, releaseName, responses, runtime, scope, tree } from './fixtures'
import {
  abortTree, analysisName, analysisRun, candidate, parked, pausedTree, rollout, rolloutNode, windowEnd, windowStart,
} from './production'

async function canaryHtml(value: unknown, context = scope, service?: string) {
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

test('only the independent observation can turn a score of one into a no-traffic statement', async () => {
  const summary = async (requests: PortalResult) => {
    const { host } = reader(responses({
      tree: ready(pausedTree()), analysis: ready(analysisRun()), requests,
    }))
    const props: PortalProps = { context: scope, host, view: 'canary' }
    const data = await investigate(props, new AbortController().signal)
    assert.ok(data)
    return renderToStaticMarkup(<CanaryView {...props} data={data} />)
  }
  const measured = { namespace: runtime, revision: candidate, requests: 0, windowStart, windowEnd }
  const idle = await summary(ready(measured))
  assert.match(idle, /No candidate traffic measured/)
  assert.match(idle, /Traffic share unknown/)
  const absent = await summary({ state: 'unavailable' })
  assert.match(absent, /missing request counter/)
  assert.doesNotMatch(absent, /No candidate traffic|successful requests/i)
  const requests = await summary(ready({ ...measured, requests: 7, totalRequests: 20 }))
  assert.match(requests, /35% of measured requests/)
  assert.match(requests, /25% candidate/)
})

test('metric failure, query error and an unsampled candidate are distinguishable in the view', async () => {
  for (const [metric, phase, expected] of [
    ['canary-scraped', 'Failed', 'Scrape failed'],
    ['success-rate', 'Failed', 'Low success rate'],
    ['success-rate', 'Error', 'Query error'],
    ['success-rate', 'Pending', 'Sample pending'],
  ]) {
    const run = analysisRun(phase, '[0]')
    run.status.metricResults = [run.status.metricResults[1]]
    run.status.metricResults[0].name = metric
    const { host } = reader(responses({ tree: ready(pausedTree()), analysis: ready(run) }))
    const props: PortalProps = { context: scope, host, view: 'canary' }
    const data = await investigate(props, new AbortController().signal)
    assert.ok(data)
    const html = renderToStaticMarkup(<CanaryView {...props} data={data} />)
    assert.ok(html.includes(expected))
    assert.ok(html.includes(metric))
    assert.match(html, /13:10:00 UTC/)
  }
})

test('a bound release remains visible while restoration is unconfirmed and afterwards', async () => {
  const pending = await canaryHtml(abortTree(true))
  assert.match(pending, /Canary aborted/)
  assert.match(pending, /Stable recovery unconfirmed/)
  assert.doesNotMatch(pending, /Stable replicas restored/)
  const restored = await canaryHtml(abortTree())
  assert.match(restored, /Stable replicas restored/)
  assert.match(restored, /Degraded/)
  assert.ok(restored.includes(releaseName))
  assert.match(restored, /binding is unchanged/)
})

test('conflicting current runs explain why candidate measurements are withheld', async () => {
  const run = analysisRun()
  const other = node('AnalysisRun', 'api-other', {}, [rollout])
  other.object = { ...run, metadata: { ...run.metadata, name: other.name, uid: other.uid } }
  const html = await canaryHtml(tree([parked, rolloutNode(), node('AnalysisRun', analysisName, run, [rollout]), other]))
  assert.match(html, /Multiple AnalysisRuns match this candidate/)
  assert.match(html, /Traffic share unknown/)
  assert.doesNotMatch(html, /Score 1|No candidate traffic/)
})

test('a binding summary without its desired generation shows the last recorded change without inferring a correction', async () => {
  const value = binding()
  const { host } = reader(responses({
    binding: ready({
      metadata: { name: value.metadata.name, namespace: scope.namespace },
      spec: value.spec, status: { conditions: value.status.conditions, lastSpecUpdateTime: value.status.lastSpecUpdateTime },
    }),
    tree: ready(abortTree()),
  }))
  const props: PortalProps = { context: scope, host, view: 'canary' }
  const data = await investigate(props, new AbortController().signal)
  assert.ok(data)
  const html = renderToStaticMarkup(<CanaryView {...props} data={data} />)
  assert.match(html, /Stable replicas restored/)
  assert.match(html, /Last recorded binding change/)
  assert.match(html, /13:00:00 UTC/)
  assert.match(html, /correction to the bound release has not been confirmed/)
  assert.doesNotMatch(html, /binding is unchanged/)
})
