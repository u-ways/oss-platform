import assert from 'node:assert/strict'
import { test } from 'node:test'
import { renderToStaticMarkup } from 'react-dom/server'
import type { PortalProps } from '../../../platform/portal/contract'
import { ArchitectureView } from '../../../platform/portal/operations/ArchitectureView'
import { investigate } from '../../../platform/portal/operations/read'
import { architectureTree, owned, workload } from './architecture'
import { marker, reader, ready, responses, scope } from './fixtures'

test('renders navigable evidence sources and excludes unrelated resources and private fields', async () => {
  const { host } = reader(responses({
    component: ready(owned), workload: ready(workload), tree: ready(architectureTree()),
  }))
  const props: PortalProps = { context: scope, host, view: 'architecture' }
  const data = await investigate(props, new AbortController().signal)
  assert.ok(data)
  const html = renderToStaticMarkup(<ArchitectureView {...props} data={data} />)
  assert.match(html, /spec\.endpoints\.http/)
  assert.match(html, /spec\.dependencies\.endpoints/)
  assert.match(html, /spec\.dependencies\.resources/)
  assert.match(html, /spec\.rules\[\]\.backendRefs/)
  assert.match(html, /spec\.workloadRef/)
  assert.match(html, /Inspect Service osp-smoke-api/)
  assert.match(html, /Follow HTTPRoute api-http/)
  assert.doesNotMatch(html, /unrelated/)
  assert.ok(!html.includes(marker))
})
