import assert from 'node:assert/strict'
import { test } from 'node:test'
import { progressOf } from '../../../platform/portal/operations/progress'
import { marker } from './fixtures'

const metadata = { generation: 4 }
const spec = {
  strategy: { canary: { steps: [
    { setWeight: 25 }, { pause: {} }, { setWeight: 50 },
    { pause: { duration: '30s' } }, { setWeight: 75 }, { pause: { duration: '30s' } },
  ] } },
}
const paused = {
  phase: 'Paused', observedGeneration: '4', stableRS: 'stable', currentPodHash: 'candidate',
  currentStepIndex: 1, pauseConditions: [{ reason: 'CanaryPauseStep' }],
}

test('reports the pause and last requested weight for each step', () => {
  const first = progressOf(metadata, spec, paused)
  assert.equal(first?.phase, 'Paused')
  assert.equal(first.pause, 'Waiting for promotion')
  assert.equal(first.step, 2)
  assert.equal(first.steps, 6)
  assert.equal(first.target, 25)
  for (const currentStepIndex of [3, 5]) {
    const later = progressOf(metadata, spec, { ...paused, currentStepIndex })
    assert.equal(later?.target, currentStepIndex === 3 ? 50 : 75)
    assert.equal(later?.pause, 'Timed pause · 30s')
  }
  const blocked = progressOf(metadata, spec, { ...paused, pauseConditions: [{ reason: 'InconclusiveAnalysis' }] })
  assert.equal(blocked?.pause, 'Analysis was inconclusive')
})

test('missing or stale status never projects the plan as an observed running step', () => {
  assert.equal(progressOf(metadata, spec, { ...paused, observedGeneration: '3' }), undefined)
  assert.equal(progressOf(metadata, spec, {}), undefined)
  for (const change of [{ currentStepIndex: 6 }, { currentStepIndex: null }, { currentPodHash: 'stable' },
    { abort: true }]) {
    assert.equal(progressOf(metadata, spec, { ...paused, ...change })?.target, undefined)
  }
  const aborted = progressOf(metadata, spec, { ...paused, abort: true })
  assert.equal(aborted?.step, undefined)
  assert.equal(aborted?.pause, undefined)
  const unknown = progressOf(metadata, spec, { ...paused, phase: marker, message: marker })
  assert.ok(!JSON.stringify(unknown).includes(marker))
})
