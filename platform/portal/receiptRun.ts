import { bounded, fields, type Connection } from './access'
import { receiptDigest } from './receiptDigest'

export type Example = { requestId: string, paymentId: string }
export type Outcome =
  | { status: 'queued' | 'processed' | 'duplicate', sequence: number }
  | { status: 'error', message: string }
export type SendReceipt = (example: Example, signal: AbortSignal) => Promise<Outcome>

// These are the two bounded patterns accepted by the application validator.
// Never compile a pattern supplied by the catalogue.
export const formats = { requestId: /^receipt-[0-9a-f]{16}$/, paymentId: /^payment-[0-9a-f]{16}$/ }

export function newExample(): Example {
  const id = Array.from(crypto.getRandomValues(new Uint8Array(8)), n => n.toString(16).padStart(2, '0')).join('')
  return { requestId: 'receipt-' + id, paymentId: 'payment-' + id }
}

export const unconfirmed = 'Delivery unconfirmed. Check the request ID before sending again.'
const failures: Record<number, string> = {
  400: 'The message failed validation. Check both identifiers.',
  401: 'Sign in again to send a test.',
  403: 'You do not have access to send a development message.',
  404: 'The development runner is unavailable. You can still validate and copy the example.',
  409: 'The request conflicts with the current contract or an earlier message. Reload before trying again.',
  413: 'The message is too large. Reset the example and check the two identifiers.',
  429: 'The development runner is busy. Wait before sending again.',
  503: 'The development runner is unavailable. Delivery is unconfirmed.',
}

// Only the reviewed receipt operation can write. The endpoint, digest and body
// are independent of page URLs, API server entries and environment preferences.
export async function sendReceipt(connection: Connection, account: string, invalidate: () => void,
  example: Example, parent: AbortSignal): Promise<Outcome> {
  const { requestId, paymentId } = example
  if (Object.keys(example).length !== 2 || typeof requestId !== 'string' || typeof paymentId !== 'string' ||
      !formats.requestId.test(requestId) || !formats.paymentId.test(paymentId)) {
    return { status: 'error', message: failures[400] }
  }
  const signal = AbortSignal.any([parent, AbortSignal.timeout(30000)])
  async function sameCaller() {
    signal.throwIfAborted()
    if (!account || await bounded(connection.identity().catch(() => ''), signal) !== account) {
      invalidate()
      throw new Error('Session changed')
    }
    signal.throwIfAborted()
  }
  let submitted = false
  try {
    const base = await bounded(connection.discover('catalog'), signal)
    const url = new URL(base + '/osp/receipts/try', connection.origin)
    if (url.origin !== connection.origin || url.username || url.password || url.search || url.hash ||
        url.pathname !== '/api/catalog/osp/receipts/try') return { status: 'error', message: failures[404] }
    await sameCaller()
    submitted = true
    try {
      const response = await bounded(connection.fetch(url.href, {
        method: 'POST', signal, cache: 'no-store', redirect: 'error', referrerPolicy: 'origin',
        headers: { 'Content-Type': 'application/json', 'X-OSP-Receipt-Digest': receiptDigest },
        body: JSON.stringify({ requestId, paymentId }),
      }), signal)
      if (response.status !== 200) return { status: 'error', message: failures[response.status] ?? unconfirmed }
      if (Number(response.headers.get('content-length')) > 1024) return { status: 'error', message: unconfirmed }
      const result = fields(await bounded(response.json(), signal))
      const { status, sequence } = result
      if (result.environment !== 'development' || result.requestId !== requestId || result.paymentId !== paymentId ||
          (status !== 'queued' && status !== 'processed' && status !== 'duplicate') ||
          typeof sequence !== 'number' || !Number.isSafeInteger(sequence) || sequence < 1) {
        return { status: 'error', message: unconfirmed }
      }
      return { status, sequence }
    } finally {
      await sameCaller()
    }
  } catch {
    return { status: 'error', message: submitted ? unconfirmed : failures[404] }
  }
}
