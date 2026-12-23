// Run inside the verified, disposable workspace. Exercise Backstage's production
// config filter and HTML injection before Chromium loads either frontend.
const assert = require('node:assert/strict')
const { existsSync, readFileSync, readdirSync, writeFileSync } = require('node:fs')
const { join } = require('node:path')
const { ConfigReader } = require('@backstage/config')
const backend = './node_modules/@backstage/plugin-app-backend/dist/lib/config/'
const { readFrontendConfig } = require(backend + 'readFrontendConfig.cjs.js')
const { injectConfigIntoHtml } = require(backend + 'injectConfigIntoHtml.cjs.js')

const baseUrl = 'https://portal.test'
const config = new ConfigReader({
  app: { baseUrl, title: 'OpenChoreo Portal', ...require('./navigation.json'), support: require('./support.json') },
  backend: { baseUrl },
  enableExperimentalRedirectFlow: true,
  permission: { enabled: true },
  openchoreo: { features: { auth: { enabled: true }, authz: { enabled: true }, workflows: { enabled: false } } },
})

async function render(appDistDir) {
  // Neither production tree may contain test fixtures or their settings.
  for (const file of readdirSync(appDistDir, { recursive: true, withFileTypes: true })) {
    if (!file.isFile()) continue
    const bytes = readFileSync(join(file.parentPath, file.name))
    for (const marker of [baseUrl, 'fixture-only', 'example.invalid/test/service:staging', 'fixture.stars.', 'receipt-0123456789abcdef', 'payments.receipt.requested.v1']) {
      assert.ok(!bytes.includes(marker), 'Synthetic data in frontend assets')
    }
  }
  const appConfigs = await readFrontendConfig({ env: {}, appDistDir, config })
  const result = ConfigReader.fromConfigs(appConfigs)
  for (const key of ['enableExperimentalRedirectFlow', 'permission.enabled', 'openchoreo.features.auth.enabled',
    'openchoreo.features.authz.enabled']) assert.equal(result.getBoolean(key), true)
  assert.equal(result.getBoolean('openchoreo.features.workflows.enabled'), false)
  assert.equal(result.getConfigArray('app.support.items')[0].getConfigArray('links')[0].getString('url'), 'http://127.0.0.1:8765/')
  const html = await injectConfigIntoHtml({ rootDir: appDistDir, appConfigs })
  assert.ok(html)
  const refs = [...html.toString().matchAll(/(?:src|href)="\/([^"]+)"/g)]
  assert.ok(refs.length)
  for (const [, path] of refs) assert.ok(existsSync(appDistDir + '/' + path), 'Missing local asset ' + path)
  writeFileSync(appDistDir + '.html', html)
}

Promise.all(['dist', 'stock'].map(render)).catch(error => {
  console.error(error.message)
  process.exitCode = 1
})
