// Use only an owner/repo slug or an exact GitHub HTTPS repository URL.
// Rebuild links from the identity, never from a run's URL or an arbitrary annotation.
export function githubSlug(value: unknown, allowUrl = true) {
  if (typeof value !== 'string' || value.length > 170) return
  const slug = allowUrl && /^https:\/\/github\.com\//i.test(value)
    ? value.slice('https://github.com/'.length).replace(/\/$/, '').replace(/\.git$/i, '')
    : value
  const parts = slug.split('/')
  const [owner, repo] = parts
  if (parts.length !== 2 || !owner || !repo || owner.length > 39 ||
      !/^[a-z0-9]+(?:-[a-z0-9]+)*$/i.test(owner) || !/^[a-z0-9._-]{1,100}$/i.test(repo) ||
      repo === '.' || repo === '..' || /\.git$/i.test(repo)) return
  return slug
}

// Only a GitHub file in the recorded repository on main. A source
// location describes the implementation, not a deployed revision.
export function sourceFile(slug: unknown, location: unknown, catalogueSlug?: unknown) {
  const repo = githubSlug(slug, false)
  if (!repo || typeof location !== 'string' || location.length > 512 ||
      (catalogueSlug !== undefined && githubSlug(catalogueSlug, false)?.toLowerCase() !== repo.toLowerCase())) return
  const base = `https://github.com/${repo}/blob/main/`
  if (!location.startsWith('url:' + base)) return
  const path = location.slice(4 + base.length)
  if (!path.split('/').every(segment => /^[a-zA-Z0-9_][a-zA-Z0-9._-]*$/.test(segment))) return
  return { href: base + path, path }
}
