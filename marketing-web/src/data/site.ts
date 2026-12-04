// Single source of verified facts and URLs for the site.
// Every number here is taken from dev-docs/performance-results.md or the README.

export const site = {
  name: 'WS Commander',
  url: 'https://wscommander.com',
  description:
    'Free, MIT-licensed native macOS dual-pane file manager built in pure Swift 5 and AppKit with Darwin syscalls, Direct SMB Copy offload, parallel transfer queue, and a built-in 30-tool MCP server.',
  version: '1.0.10',
  stage: 'Beta',
  versionLabel: '1.0.10 Beta',
  build: '11',
  minMacOS: '13.0',
  repo: 'https://github.com/wsagency/wscommander',
  orgUrl: 'https://github.com/wsagency',
  issues: 'https://github.com/wsagency/wscommander/issues',
  newIssue: 'https://github.com/wsagency/wscommander/issues/new',
  releases: 'https://github.com/wsagency/wscommander/releases',
  license: 'https://github.com/wsagency/wscommander/blob/main/LICENSE',
  changelog: 'https://github.com/wsagency/wscommander/blob/main/CHANGELOG.md',
  benchmarksDir: 'https://github.com/wsagency/wscommander/tree/main/Benchmarks',
  perfResults: 'https://github.com/wsagency/wscommander/blob/main/dev-docs/performance-results.md',
  automationDoc: 'https://github.com/wsagency/wscommander/blob/main/dev-docs/automation-api.md',
  download:
    'https://github.com/wsagency/wscommander/releases/download/v1.0.10/WS-Commander-1.0.10-universal-notarized.zip',
  downloadFile: 'WS-Commander-1.0.10-universal-notarized.zip',
  sha256: '54977cc1c5f69c0381dbaf8552b60762389a9d859ecd6f400400b10f892c11e3',
  designSystem: 'https://design.wscommander.com',
  creator: { name: 'Kristijan Lukačin', handle: '@klukacin', url: 'https://github.com/klukacin' },
  agency: {
    name: 'WS Agency',
    legal: 'WEB solutions Ltd',
    url: 'https://ws.agency/',
    contact: 'https://ws.agency/contact',
    email: 'hello@ws.agency',
    address: {
      street: 'Markusevecka cesta 115',
      city: 'Zagreb',
      postalCode: 'HR-10000',
      country: 'HR',
    },
  },
} as const;

export const wscPath = '/Applications/WS Commander.app/Contents/Resources/bin/wsc';
