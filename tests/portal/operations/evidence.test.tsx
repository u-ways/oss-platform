import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import type { PortalContext, PortalProps } from '../../../platform/portal/contract'
import { DiagnosticsView } from '../../../platform/portal/operations/DiagnosticsView'
import { Sources } from '../../../platform/portal/operations/evidence'
import { investigate } from '../../../platform/portal/operations/read'
import {
  binding, development, developmentTree, eventFor, failingPod, marker,
  reader, ready, releaseName, responses,
} from './fixtures'

test('scoped evidence and release builders get the entire selection, without source text or arbitrary URLs', async () => {
  const { host } = reader(responses({
    tree: ready(developmentTree([failingPod('api-pod')])),
    events: ready([eventFor('api-pod', 'ImagePullBackOff', '04', 4)]),
  }, 'development'))
  const destinations: PortalContext[] = []
  host.href = (view, context) => {
    destinations.push(context)
    if (view === 'metrics') return '//external.invalid/private'
    return '/' + view + '/' + context.namespace + '/' + context.project + '/' + context.component +
      '?env=' + context.environment + '&timeRange=10m'
  }
  const props: PortalProps = { context: development, view: 'diagnostics', host }
  const data = await investigate(props, new AbortController().signal)
  assert.ok(data)
  const html = renderToStaticMarkup(<DiagnosticsView {...props} data={data} />)
  assert.equal(html.match(/ImagePullBackOff/g)?.length, 1)
  assert.match(html, /4 warnings/)
  assert.match(html, /Pod api-pod/)
  assert.match(html, /last 10 minutes/)
  assert.match(html, /published image tag and package visibility/)
  for (const view of ['service', 'events', 'logs']) {
    assert.ok(html.includes('/' + view + '/team-payments/payments/osp-smoke-api?env=development&amp;timeRange=10m'))
  }
  assert.equal(destinations.length, 4)
  for (const context of destinations) assert.deepEqual(context, development)
  assert.ok(!html.includes(marker))
  assert.doesNotMatch(html, /external\.invalid/)
  host.href = () => undefined
  const standalone = renderToStaticMarkup(<DiagnosticsView {...props} data={data} />)
  assert.ok(standalone.includes(releaseName))
  assert.doesNotMatch(standalone, /href=/)
})

test('policy remediation has an in-page destination and a denied tree exposes no saved details', async () => {
  const b = binding('development')
  Object.assign(b.status.conditions[0], { reason: 'AdmissionDenied', constraint: 'enforce-code-coverage-simple' })
  const { host } = reader(responses({ binding: ready(b), tree: { state: 'denied' } }, 'development'))
  const props: PortalProps = { context: development, view: 'diagnostics', host }
  const data = await investigate(props, new AbortController().signal)
  assert.ok(data)
  const html = renderToStaticMarkup(<>
    <DiagnosticsView {...props} data={data} />
    <Sources data={data} retry={() => {}} />
  </>)
  assert.match(html, /href="#osp-admission-guide"/)
  assert.match(html, /id="osp-admission-guide"/)
  assert.match(html, /full commit SHA/)
  assert.match(html, /Access denied/)
  assert.match(html, /signed-in account/)
  assert.match(html, /Retry this selection/)
  assert.doesNotMatch(html, /api-pod|PRIVATE_FIXTURE_VALUE/)
})
