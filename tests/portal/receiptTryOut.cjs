// Run as part of the pinned catalogue test, using the processed graph and
// a loopback HTTP listener. No runner or user credentials enter the fixture.
async function testReceiptTryOut(graph) {
  const express = require('express')
  const { receiptTryOut } = require(`./plugins/${catalog}/src/receiptTryOut.ts`)
  const definition = graph.find(row => ref(row) === receipt).spec.definition
  const digest = require('node:crypto').createHash('sha256').update(definition).digest('hex')
  const credentials = { principal: { type: 'user', userEntityRef: 'user:default/reader' } }
  const origin = 'http://portal.invalid'
  const app = express()
  let visible = graph
  let authenticated = true
  const auth = { credentials: async (_, opts) => {
    assert.deepEqual(opts.allow, ['user'])
    if (!authenticated) throw new Error('denied')
    return credentials
  } }
  const service = { getEntitiesByRefs: async ({ entityRefs }, options) => {
    assert.equal(options.credentials, credentials)
    return { items: entityRefs.map(id => visible.find(row => ref(row) === id)) }
  } }
  app.use('/api/catalog', receiptTryOut(auth, service, origin))
  app.use((error, _request, response, _next) => response.sendStatus(error.status ?? 500))
  const server = app.listen(0, '127.0.0.1')
  await require('node:events').once(server, 'listening')
  const url = 'http://127.0.0.1:' + server.address().port + '/api/catalog/osp/receipts/try'
  const sample = { requestId: 'receipt-a1b2c3d4e5f67890', paymentId: 'payment-fedcba0987654321' }
  const answer = { ...sample, environment: 'development', status: 'processed', sequence: 3 }
  const run = (body = sample, extra = {}, query = '') => originalFetch(url + query, {
    method: 'POST', body: JSON.stringify(body),
    headers: { Origin: origin, 'Content-Type': 'application/json', 'X-OSP-Receipt-Digest': digest, ...extra },
  })
  let response = { ...answer, ignored: 'must not be forwarded' }
  let calls = 0
  const savedFetch = global.fetch
  global.fetch = async (target, options) => {
    calls++
    assert.equal(target, 'http://receipt-try-out.openchoreo-control-plane.svc.cluster.local:8080/try')
    assert.equal(options.method, 'POST')
    assert.equal(options.redirect, 'error')
    assert.deepEqual(options.headers, { 'Content-Type': 'application/json', 'X-OSP-Receipt-Digest': digest })
    assert.deepEqual(JSON.parse(options.body), sample)
    const result = await response
    if (result instanceof Error) throw result
    const body = JSON.stringify(result)
    return new Response(body, { headers: { 'Content-Type': 'application/json', 'Content-Length': String(Buffer.byteLength(body)) } })
  }
  try {
    assert.equal((await originalFetch(url)).status, 404)
    authenticated = false
    assert.equal((await run()).status, 401)
    authenticated = true
    for (const missing of [receipt, sender]) {
      visible = graph.filter(row => ref(row) !== missing)
      assert.equal((await run()).status, 403)
    }
    visible = structuredClone(graph)
    visible.find(row => ref(row) === receipt).spec.definition += ' '
    assert.equal((await run()).status, 409)
    visible = graph
    assert.equal((await run(sample, { 'X-OSP-Receipt-Digest': 'unknown' })).status, 409)
    assert.equal((await run(sample, { Origin: 'http://other.invalid' })).status, 403)
    assert.equal((await run(sample, {}, '?environment=staging')).status, 400)
    for (const change of [{ environment: 'production' }, { subject: 'other' }, { paymentId: 'text' }, { requestId: 1 }]) {
      assert.equal((await run({ ...sample, ...change })).status, 400)
    }
    assert.equal((await run({ ...sample, extra: 'x'.repeat(512) })).status, 413)
    assert.equal(calls, 0)
    const result = await run()
    assert.equal(result.status, 200)
    assert.equal(result.headers.get('cache-control'), 'no-store')
    assert.deepEqual(await result.json(), answer)
    for (const change of [{ environment: 'production' }, { requestId: 'different' }, { status: 'unknown' }, { sequence: 0 }]) {
      response = { ...answer, ...change }
      assert.equal((await run()).status, 503)
    }
    response = new DOMException('private', 'TimeoutError')
    assert.equal((await run()).status, 504)
    assert.equal(calls, 6)
    const dispatched = Promise.withResolvers()
    const waiting = Promise.withResolvers()
    response = { then(resolve) { dispatched.resolve(); waiting.promise.then(resolve) } }
    const active = run()
    await Promise.race([dispatched.promise, active.then(() => assert.fail('never dispatched'))])
    assert.equal((await run()).status, 429)
    waiting.resolve(answer)
    assert.equal((await active).status, 200)
    assert.equal(calls, 7)
  } finally {
    global.fetch = savedFetch
    server.close()
    server.closeAllConnections()
  }
  console.log('PASS authorised receipt Try Out, development target, isolation and uncertain results')
}
