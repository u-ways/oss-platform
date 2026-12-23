import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { entries, teamName } from '../../platform/portal/catalogue'
import { appProblem, preview, reserved } from '../../platform/portal/commands'
import { directory, scope, partner } from './example'

const teams = entries(directory(scope, partner).group)

test('the preview agrees with the actual osp app and team naming rules', () => {
  const samples = [
    '', 'a', 'az', 'a01', 'orders-api', ...[23, 24, 25, 39, 40, 41].map(length => 'x'.repeat(length)),
    '01-api', 'app9-1', '-invalid', 'app-', 'app--name', 'App', 'apps_1', 'påyments',
    ' aa', 'name ', 'a.b', '$(id)', 'a/b', 'a\nb', 'name\n', 'name\r', 'name\t', 'a;b', 'a|b',
    'x'.repeat(10000), 'payments', 'delivery', ...reserved,
  ]
  // Import the pure naming functions. No osp command or network client runs.
  const oracle = JSON.parse(execFileSync('python3', ['-I', '-B', '-c', `
import json, sys
sys.path.insert(0, 'cli/src')
from osp.errors import UsageError
from osp.naming import check_app_name, team_name_problem
from osp.settings import RESERVED_REPOSITORIES
def valid(name):
    try:
        check_app_name(name, ['payments', 'delivery'])
    except UsageError:
        return False
    return True
print(json.dumps({'reserved': sorted(RESERVED_REPOSITORIES),
                  'rules': [[valid(name), team_name_problem(name) is None] for name in json.load(sys.stdin)]}))
`], { encoding: 'utf8', input: JSON.stringify(samples) }))
  assert.deepEqual([...reserved].sort(), oracle.reserved)
  assert.deepEqual(samples.map(name => [!appProblem(name, teams), teamName(name)]), oracle.rules)
  for (const name of samples) {
    if (appProblem(name, teams)) assert.equal(preview(name, 'payments', teams), undefined)
  }
})

test('only the exact visible team and a valid app name can produce a preview', () => {
  assert.equal(preview('orders-api', 'payments', teams), 'just run-osp app create orders-api --team payments --dry-run')
  for (const candidate of ['', 'unknown', 'team-payments', 'payments ', 'payments;id', 'payments\n', '--help', 'payments/../x']) {
    assert.equal(preview('orders-api', candidate, teams), undefined)
  }
  assert.equal(preview('orders-api', 'payments', []), undefined)
  assert.equal(preview('orders-api', 'payments', [{ ...teams[0], name: 'team-payments', ref: 'group:other/team-payments' }]), undefined)
})
