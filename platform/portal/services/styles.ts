// The host supplies theme tokens, typography, focus rings and tap targets.
// Keep the service layouts scoped to the mounted module, including in Backstage.
export const serviceStyles = `
  .osp-portal .osp-services {
    container-type: inline-size;
    font-size: .9375rem;
    align-content: start;
  }
  .osp-services h2 { font-size: 1.25rem }
  .osp-services h3 { font-size: 1.05rem }
  .osp-services :is(code, pre) { font-size: .875rem }
  .osp-services ul { padding-inline-start: 1.2rem }
  .osp-services ul > li + li { margin-top: .25rem }
  .osp-services summary { padding-block: .4rem; font-weight: 550 }
  .osp-services summary::marker { color: var(--osp-muted) }
  .osp-services summary:hover { color: var(--osp-accent) }
  .osp-services select {
    background: var(--osp-surface);
    border: 1px solid var(--osp-border);
    border-radius: .5rem;
    min-height: 2.75rem;
    padding: .4rem .75rem;
  }
  .osp-portal .osp-services .osp-card {
    container-type: inline-size;
    align-content: start;
    gap: .7rem;
  }
  .osp-portal .osp-services .osp-row { gap: .5rem .75rem }
  .osp-portal .osp-services .osp-button { font-size: .875rem }
  .osp-services .osp-status {
    border-radius: .4rem;
    color: var(--osp-muted);
    background: color-mix(in srgb, currentColor 9%, transparent);
    padding: .14rem .55rem;
    line-height: 1.6;
  }
  .osp-services .osp-sources { color: var(--osp-muted); font-size: .875rem }
  .osp-services .osp-facts { margin: 0 }
  .osp-services .osp-facts > div {
    display: grid;
    grid-template-columns: 6rem minmax(0, 1fr);
    padding-block: .45rem;
    gap: .125rem .75rem;
  }
  .osp-services .osp-facts > div + div { border-top: 1px solid var(--osp-border) }
  .osp-services .osp-facts dd { margin: 0; overflow-wrap: anywhere }
  @container (max-width: 22rem) {
    .osp-services .osp-facts > div { grid-template-columns: auto }
    .osp-services .osp-facts dt { font-size: .8125rem }
  }
  @media (pointer: coarse) {
    .osp-services summary { min-height: 2.75rem }
  }
`
