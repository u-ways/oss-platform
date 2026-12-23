import { fields, name } from './source'

// The host compares authorised workload overrides. Project an allow-list of
// setting names only. An absent summary cannot establish that values agree.
type Settings = { releaseName: string, settings: string[] }
type Changes = Map<string, Settings>

export function configurationChanges(value: unknown): Changes {
  const changes: Changes = new Map()
  for (const [environment, row] of Object.entries(fields(value))) {
    const result = fields(row)
    const releaseName = name(result.releaseName)
    const settings = result.settings
    if (releaseName && Array.isArray(settings) &&
        settings.every(item => typeof item === 'string' && /^[a-z_][a-z0-9_]{0,127}$/i.test(item))) {
      changes.set(environment, { releaseName, settings: [...new Set<string>(settings)].sort() })
    }
  }
  return changes
}

type BoundSettings = { release?: string, changes: Changes }

export function changedSettings(
  before: BoundSettings, from: string, after: BoundSettings, to: string,
): string[] | undefined {
  const forward = after.changes.get(from)
  const reverse = before.changes.get(to)
  if (!before.release || !after.release ||
      (forward && forward.releaseName !== before.release) ||
      (reverse && reverse.releaseName !== after.release)) return
  if (forward && reverse && forward.settings.join(',') !== reverse.settings.join(',')) return
  return forward?.settings ?? reverse?.settings
}
