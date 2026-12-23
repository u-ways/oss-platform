// Part of Backstage's catalogue module. This route can only exercise the isolated
// synthetic runner. The browser has no control over delivery or network routing.
import { createHash } from 'node:crypto'
import type { HttpAuthService, HttpRouterService } from '@backstage/backend-plugin-api'
import type { CatalogService } from '@backstage/plugin-catalog-node'
import { stringifyEntityRef } from '@backstage/catalog-model'
import { definition } from './receiptDefinition'
import { ours } from './catalogue'

const endpoint = 'http://receipt-try-out.openchoreo-control-plane.svc.cluster.local:8080/try'
const digest = createHash('sha256').update(definition).digest('hex')
const api = 'api:team-payments/payment-receipts'
const publisher = 'component:team-payments/receipt-publisher'
const fields = JSON.parse(definition).channels.receipts.messages.ReceiptRequested.payload.properties
const requestId = new RegExp(fields.requestId.pattern)
const paymentId = new RegExp(fields.paymentId.pattern)

function valid(value: unknown): value is {requestId: string, paymentId: string} {
  if (!value || typeof value !== 'object' || Object.keys(value).length !== 2) return false
  const row = value as Record<string, unknown>
  return typeof row.requestId === 'string' && requestId.test(row.requestId) &&
    typeof row.paymentId === 'string' && paymentId.test(row.paymentId)
}

type Handler = Parameters<HttpRouterService['use']>[0]

export function receiptTryOut(auth: HttpAuthService, catalog: CatalogService, appUrl: string): Handler {
  const origin = new URL(appUrl).origin
  const active = new Set<string>()
  return async (req, res, next) => {
    if (req.method !== 'POST' || req.path !== '/osp/receipts/try') return next()
    res.set('Cache-Control', 'no-store')
    if (req.get('origin') !== origin) return res.sendStatus(403)
    const size = Number(req.get('content-length'))
    if (size > 512) return res.sendStatus(413)
    if (!req.is('application/json') || req.originalUrl.includes('?') || req.get('content-encoding') ||
        !Number.isInteger(size) || size <= 0) return res.sendStatus(400)
    let payload: unknown = req.body
    if (!req.readableEnded) {
      try {
        const chunks: Buffer[] = []
        for await (const chunk of req) chunks.push(Buffer.from(chunk))
        payload = JSON.parse(Buffer.concat(chunks).toString('utf8'))
      } catch {
        return res.sendStatus(400)
      }
    }
    if (!valid(payload)) return res.sendStatus(400)
    if (req.get('x-osp-receipt-digest') !== digest) return res.sendStatus(409)
    let credentials
    try {
      credentials = await auth.credentials(req, { allow: ['user'] })
    } catch {
      return res.sendStatus(401)
    }
    const caller = credentials.principal.userEntityRef
    if (!caller || credentials.principal.type !== 'user') return res.sendStatus(403)
    if (active.size >= 6 || active.has(caller)) return res.sendStatus(429)
    active.add(caller)
    try {
      const { items: [contract, sender] } = await catalog.getEntitiesByRefs(
        { entityRefs: [api, publisher] }, { credentials })
      if (!contract || !sender || !ours(contract) || stringifyEntityRef(sender) !== publisher ||
          sender.metadata.labels?.['openchoreo.io/managed'] !== 'true' ||
          sender.metadata.annotations?.['backstage.io/managed-by-location'] !== 'provider:OpenChoreoEntityProvider' ||
          sender.spec?.owner !== 'group:default/team-payments' || sender.spec.system !== 'payments' ||
          [contract, sender].some(row => row.metadata.annotations?.['backstage.io/orphan'] === 'true' ||
            row.metadata.annotations?.['openchoreo.io/deletion-timestamp']) ||
          !contract.relations?.some(edge => edge.type === 'apiProvidedBy' && edge.targetRef === publisher) ||
          !sender.relations?.some(edge => edge.type === 'providesApi' && edge.targetRef === api)) return res.sendStatus(403)
      if (contract.spec?.definition !== definition) return res.sendStatus(409)

      const { requestId, paymentId } = payload
      const run = await fetch(endpoint, {
        method: 'POST', redirect: 'error', signal: AbortSignal.timeout(8000),
        headers: { 'Content-Type': 'application/json', 'X-OSP-Receipt-Digest': digest },
        body: JSON.stringify({ requestId, paymentId }),
      })
      if (!run.ok) {
        await run.body?.cancel()
        return res.sendStatus([400, 409, 429].includes(run.status) ? run.status : 503)
      }
      const length = Number(run.headers.get('content-length'))
      if (run.status !== 200 || !Number.isInteger(length) || length < 1 || length > 1024 ||
          run.headers.has('content-encoding') || run.headers.get('content-type')?.split(';')[0] !== 'application/json') {
        await run.body?.cancel()
        return res.sendStatus(503)
      }
      const answer = await run.json()
      if (answer?.environment !== 'development' || answer.requestId !== requestId || answer.paymentId !== paymentId ||
          !Number.isSafeInteger(answer.sequence) || answer.sequence < 1 ||
          !['processed', 'duplicate'].includes(answer.status)) return res.sendStatus(503)
      return res.json({ requestId, paymentId, environment: 'development', status: answer.status, sequence: answer.sequence })
    } catch (error) {
      return res.sendStatus(error instanceof Error && error.name === 'TimeoutError' ? 504 : 503)
    } finally {
      active.delete(caller)
    }
  }
}
