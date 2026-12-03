// Token values mirrored from public/tokens.css. Contrast ratios on the page are
// computed from these at build time, so keep both files in sync.

export type ThemeKey = 'dark' | 'light';

export interface ColorToken {
  name: string;
  value: string;
  role: string;
}

export const themes: Record<ThemeKey, { title: string; subtitle: string; tokens: ColorToken[] }> = {
  dark: {
    title: 'Obsidian Instrument',
    subtitle: 'Default · data-theme="dark"',
    tokens: [
      { name: '--bg-canvas', value: '#07090d', role: 'Page canvas' },
      { name: '--bg-surface-1', value: '#0e1218', role: 'Cards, panes' },
      { name: '--bg-surface-2', value: '#151b24', role: 'Raised rows, inputs' },
      { name: '--bg-glass', value: 'rgba(14, 18, 24, 0.78)', role: 'Glass chrome' },
      { name: '--border-subtle', value: 'rgba(255, 255, 255, 0.10)', role: 'Hairline dividers' },
      { name: '--border-ui', value: '#5e6e85', role: 'Control borders' },
      { name: '--fg-primary', value: '#f2f5f9', role: 'Primary text' },
      { name: '--fg-secondary', value: '#b0bccd', role: 'Secondary text' },
      { name: '--fg-muted', value: '#8f9db2', role: 'Muted text' },
      { name: '--accent-amber', value: '#f5a623', role: 'Cursor, graphics' },
      { name: '--accent-amber-text', value: '#f7b84b', role: 'Amber text' },
      { name: '--accent-cobalt', value: '#6c9bff', role: 'Links, info' },
      { name: '--focus-ring', value: '#80b0ff', role: 'Focus outline' },
      { name: '--cta-bg', value: '#ffffff', role: 'Primary CTA fill' },
      { name: '--cta-fg', value: '#07090d', role: 'Primary CTA text' },
      { name: '--success', value: '#45de94', role: 'Success' },
      { name: '--warning', value: '#f7b84b', role: 'Warning' },
      { name: '--danger', value: '#ff7575', role: 'Danger' },
    ],
  },
  light: {
    title: 'Brushed Alabaster',
    subtitle: 'data-theme="light"',
    tokens: [
      { name: '--bg-canvas', value: '#f6f4ee', role: 'Page canvas' },
      { name: '--bg-surface-1', value: '#ffffff', role: 'Cards, panes' },
      { name: '--bg-surface-2', value: '#eae6dc', role: 'Raised rows, inputs' },
      { name: '--bg-glass', value: 'rgba(255, 255, 255, 0.82)', role: 'Glass chrome' },
      { name: '--border-subtle', value: 'rgba(20, 25, 32, 0.12)', role: 'Hairline dividers' },
      { name: '--border-ui', value: '#647182', role: 'Control borders' },
      { name: '--fg-primary', value: '#141920', role: 'Primary text' },
      { name: '--fg-secondary', value: '#3b4758', role: 'Secondary text' },
      { name: '--fg-muted', value: '#505d70', role: 'Muted text' },
      { name: '--accent-amber', value: '#b45d00', role: 'Cursor, graphics' },
      { name: '--accent-amber-text', value: '#8c4b00', role: 'Amber text' },
      { name: '--accent-cobalt', value: '#1d4ed8', role: 'Links, info' },
      { name: '--focus-ring', value: '#1d4ed8', role: 'Focus outline' },
      { name: '--cta-bg', value: '#141920', role: 'Primary CTA fill' },
      { name: '--cta-fg', value: '#ffffff', role: 'Primary CTA text' },
      { name: '--success', value: '#0a6c3e', role: 'Success' },
      { name: '--warning', value: '#8c4b00', role: 'Warning' },
      { name: '--danger', value: '#c02626', role: 'Danger' },
    ],
  },
};

export const brandHarmony = [
  { name: 'Original Amber', token: '--brand-ws-amber', value: '#ea9423', note: 'WS Agency Original identity. The root of every warm accent.' },
  { name: 'Blue Cobalt', token: '--brand-ws-blue', value: '#3864ff', note: 'WS Agency Blue. Bridged into the UI as --accent-cobalt for legible links.' },
  { name: 'WS Commander Cursor', token: '--brand-wsc-cursor', value: '#f5a623', note: 'The active-row cursor. A brighter amber tuned for Obsidian glass.' },
];

/** WCAG 2.x relative luminance of a #rrggbb colour. */
function luminance(hex: string): number {
  const h = hex.replace('#', '');
  const [r, g, b] = [0, 2, 4].map((i) => {
    const c = parseInt(h.slice(i, i + 2), 16) / 255;
    return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

export function contrast(a: string, b: string): number {
  const [hi, lo] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (hi + 0.05) / (lo + 0.05);
}

export type PairKind = 'text' | 'ui';

export interface Rating {
  ratio: number;
  label: string;
  level: 'aaa' | 'aa' | 'ui' | 'fail';
}

export function rate(ratio: number, kind: PairKind): Rating {
  const r = Math.floor(ratio * 10) / 10; // truncate so we never round up into a pass
  if (kind === 'ui') return { ratio: r, label: r >= 3 ? 'UI 3:1' : 'Below 3:1', level: r >= 3 ? 'ui' : 'fail' };
  if (r >= 7) return { ratio: r, label: 'AAA', level: 'aaa' };
  if (r >= 4.5) return { ratio: r, label: 'AA', level: 'aa' };
  return { ratio: r, label: 'Fail', level: 'fail' };
}

/** Foreground tokens checked against canvas and surface-1 in both themes. */
export const contrastRows: { token: string; role: string; kind: PairKind }[] = [
  { token: '--fg-primary', role: 'Body & headings', kind: 'text' },
  { token: '--fg-secondary', role: 'Supporting copy', kind: 'text' },
  { token: '--fg-muted', role: 'Labels, captions', kind: 'text' },
  { token: '--accent-amber-text', role: 'Amber text', kind: 'text' },
  { token: '--accent-cobalt', role: 'Links, info', kind: 'text' },
  { token: '--success', role: 'Success text', kind: 'text' },
  { token: '--danger', role: 'Danger text', kind: 'text' },
  { token: '--accent-amber', role: 'Cursor, graphics', kind: 'ui' },
  { token: '--border-ui', role: 'Control borders', kind: 'ui' },
  { token: '--focus-ring', role: 'Focus outline', kind: 'ui' },
];

export function tokenValue(theme: ThemeKey, name: string): string {
  const t = themes[theme].tokens.find((x) => x.name === name);
  if (!t) throw new Error(`Unknown token ${name}`);
  return t.value;
}

export const spacing = [
  { token: '--space-1', px: 4 },
  { token: '--space-2', px: 8 },
  { token: '--space-3', px: 12 },
  { token: '--space-4', px: 16 },
  { token: '--space-6', px: 24 },
  { token: '--space-8', px: 32 },
  { token: '--space-12', px: 48 },
  { token: '--space-16', px: 64 },
  { token: '--space-24', px: 96 },
];

export const radii = [
  { token: '--radius-badge', px: 3, use: 'Hairline badge' },
  { token: '--radius-control', px: 8, use: 'Control' },
  { token: '--radius-card', px: 12, use: 'Card' },
  { token: '--radius-window', px: 16, use: 'macOS window' },
];

export const typeScale = [
  { token: '--text-display-1', size: 72, lh: '1.0', weight: 800, tracking: '-0.045em', family: 'Manrope', css: 'display', sample: 'Dual-pane' },
  { token: '--text-display-2', size: 48, lh: '1.05', weight: 750, tracking: '-0.04em', family: 'Manrope', css: 'display', sample: 'Obsidian glass' },
  { token: '--text-title', size: 32, lh: '1.15', weight: 700, tracking: '-0.03em', family: 'Manrope', css: 'display', sample: 'Operations queue' },
  { token: '--text-heading', size: 22, lh: '1.25', weight: 650, tracking: '-0.02em', family: 'Manrope', css: 'display', sample: 'Command palette' },
  { token: '--text-body-lg', size: 18, lh: '1.6', weight: 400, tracking: '0', family: 'Inter', css: 'sans', sample: 'Copy, move and compare.' },
  { token: '--text-body', size: 15, lh: '1.6', weight: 400, tracking: '0', family: 'Inter', css: 'sans', sample: 'Files stay where you put them.' },
  { token: '--text-small', size: 13, lh: '1.5', weight: 500, tracking: '0', family: 'Inter', css: 'sans', sample: '2,401 items · 18.4 GB free' },
  { token: '--text-label', size: 12, lh: '1.4', weight: 500, tracking: '0.08em', family: 'JetBrains Mono', css: 'mono', sample: 'OPERATIONS · F5' },
];

export const icons = [
  { id: 'metal', name: 'Brushed Metal', tag: 'Default', file: '/icons/icon-metal.png', note: 'The shipping Dock icon. Machined aluminium with an amber cursor.' },
  { id: 'glass-white', name: 'Glass White', tag: 'Finish', file: '/icons/icon-glass-white.png', note: 'Frosted white glass. Reads best on dark wallpapers.' },
  { id: 'glass-dark', name: 'Glass Dark', tag: 'Finish', file: '/icons/icon-glass-dark.png', note: 'Smoked obsidian glass for light, airy Docks.' },
  { id: 'glass-red', name: 'Glass Red', tag: 'Finish', file: '/icons/icon-glass-red.png', note: 'Ruby glass, a nod to the WS Agency Red identity.' },
  { id: 'glass-blue', name: 'Glass Blue', tag: 'Finish', file: '/icons/icon-glass-blue.png', note: 'Cobalt glass echoing WS Agency Blue #3864ff.' },
];
