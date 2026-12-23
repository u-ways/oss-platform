import assert from 'node:assert/strict'
import { test } from 'node:test'
import { sourceFile } from '../../platform/portal/monorepo'

test('a source file must agree with the recorded GitHub repository and stay in its main tree', () => {
  const slug = 'team/receipts'
  const root = 'https://github.com/team/receipts/blob/main/'
  const path = 'clients/receipt.py'
  const valid = 'url:' + root + path
  assert.deepEqual(sourceFile(slug, valid, 'Team/Receipts'), { href: root + path, path })
  for (const value of [null, {}, '', root + path, 'url:' + root,
    valid.replace('/main/', '/other/'), valid.replace('github.com', 'github.com.example'),
    ...['../a', 'c/../b', 'a//b', 'a%2fb', 'a?b', 'a#b', 'c/./b'].map(key => 'url:' + root + key),
  ]) assert.equal(sourceFile(slug, value), undefined)
  assert.equal(sourceFile(slug, valid, 'other/receipts'), undefined)
  assert.equal(sourceFile('other/receipts', valid), undefined)
  assert.equal(sourceFile(undefined, valid), undefined)
})
