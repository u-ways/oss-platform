import type { PortalContext, PortalHost, PortalResult, PortalSource } from '../../../platform/portal/contract'
import type { FixtureRow } from '../fixture'

export const context: PortalContext = {
  namespace: 'team-amber', project: 'amber', component: 'ledger', environment: 'development',
}
export const otherTeam = { ...context, namespace: 'team-blue', project: 'blue' }
export const commit = 'a1'.repeat(20)
export const repository = 'example/ledger'
export const observedAt = '2026-02-02T12:02:00Z'

export function ready(data: unknown): PortalResult {
  return { state: 'ready', data, observedAt }
}

export type Row = FixtureRow
export type Replies = Partial<Record<PortalSource, PortalResult>>

export function rows(scope: PortalContext, replies: Replies): Row[] {
  return Object.entries(replies).map(([source, result]) => ({ source: source as PortalSource, scope, result }))
}

export function fixtures(scope = context, repo = repository) {
  const { component, namespace, project, environment } = scope
  const owner = { componentName: component, projectName: project }
  const group = `group:default/${namespace}`
  const releaseName = `${component}-${environment}-v1`
  const image = `ghcr.io/${repo}:${commit}`
  return {
    component: {
      metadata: {
        name: component, namespace,
        annotations: { 'github.com/project-slug': repo, 'backstage.io/owner': group },
      },
      spec: { owner: { projectName: project } },
    },
    catalogue: {
      component: {
        metadata: {
          name: component, namespace,
          annotations: {
            'openchoreo.io/component': component, 'openchoreo.io/namespace': namespace, 'openchoreo.io/project': project,
          },
        },
        spec: { owner: group, system: project },
      },
      apis: [],
    },
    binding: {
      metadata: { name: `${component}-${environment}`, namespace, generation: 3 },
      spec: { owner, environment, releaseName },
      status: { conditions: [{ type: 'Ready', status: 'True', observedGeneration: 3 }] },
    },
    release: {
      metadata: { name: releaseName, namespace },
      spec: {
        owner,
        workload: {
          container: { image },
          source: { repository: `https://github.com/${repo}`, commit, authoredAt: '2026-02-01T10:00:00Z' },
        },
      },
    },
    builds: [
      { id: 12, repository: repo, commit: 'be'.repeat(20), at: '2026-02-02T11:00:00Z', outcome: 'success' },
      { id: 11, repository: 'example/other', commit, at: '2026-02-02T10:00:00Z', outcome: 'success' },
      { id: 10, repository: repo, commit, at: '2026-02-01T10:30:00Z', outcome: 'failure' },
    ],
  }
}

export function serviceRows(scope = context, override: Replies = {}, repo = repository) {
  const data = fixtures(scope, repo)
  return rows(scope, {
    component: ready(data.component), catalogue: ready(data.catalogue),
    binding: ready(data.binding), release: ready(data.release), builds: ready(data.builds),
    ...override,
  })
}

export const links: PortalHost['href'] = (view, scope) =>
  `/${scope.namespace}/${scope.project}/${scope.component}/${scope.environment}/${view}`
