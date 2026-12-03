// Single source of verified facts and URLs for the site.
// Every number here is taken from dev-docs/performance-results.md or the README.

export const site = {
  name: 'WS Commander',
  url: 'https://wscommander.com',
  version: '1.0.8',
  stage: 'Beta',
  versionLabel: '1.0.8 Beta',
  build: '9',
  minMacOS: '13.0',
  repo: 'https://github.com/wsagency/wscommander',
  issues: 'https://github.com/wsagency/wscommander/issues',
  newIssue: 'https://github.com/wsagency/wscommander/issues/new',
  releases: 'https://github.com/wsagency/wscommander/releases',
  license: 'https://github.com/wsagency/wscommander/blob/main/LICENSE',
  changelog: 'https://github.com/wsagency/wscommander/blob/main/CHANGELOG.md',
  benchmarksDir: 'https://github.com/wsagency/wscommander/tree/main/Benchmarks',
  perfResults: 'https://github.com/wsagency/wscommander/blob/main/dev-docs/performance-results.md',
  automationDoc: 'https://github.com/wsagency/wscommander/blob/main/dev-docs/automation-api.md',
  download:
    'https://github.com/wsagency/wscommander/releases/download/v1.0.8/WS-Commander-1.0.8-universal-notarized.zip',
  downloadFile: 'WS-Commander-1.0.8-universal-notarized.zip',
  sha256: '9ba1b582b9f631ca7be0500b3438a5df0aa7e1993df19abeb6d23f21e2861638',
  designSystem: 'https://design.wscommander.com',
  creator: { name: 'Kristijan Lukačin', handle: '@klukacin', url: 'https://github.com/klukacin' },
  agency: {
    name: 'WS Agency',
    legal: 'WEB solutions Ltd',
    url: 'https://ws.agency/',
    contact: 'https://ws.agency/contact',
    email: 'hello@ws.agency',
  },
} as const;

export const wscPath = '/Applications/WS Commander.app/Contents/Resources/bin/wsc';
