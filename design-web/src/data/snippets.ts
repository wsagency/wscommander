// Copyable snippets. The credit markup follows the accessible pattern from
// https://design.ws.agency/examples/footer.html with WS Commander asset paths.

const heart =
  '<svg class="wsa-heart" width="20.48" height="20" aria-hidden="true" xmlns="http://www.w3.org/2000/svg" viewBox="0.67 0.17 22.66 22.13" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linejoin="round" stroke-linecap="round"><path d="M12 21C10 19 2 13 2 7a5 5 0 0 1 10-1 5 5 0 0 1 10 1c0 6-8 12-10 14Z"/></svg>';

export const heartSvg = heart;

export function creditHtml(appearance: 'light' | 'dark' | 'auto', withName = false): string {
  return (
    `<a class="wsa-brand wsa-credit" data-identity="original" data-appearance="${appearance}" href="https://ws.agency/" aria-label="Made with love by WS Agency">` +
    `<span>Made with <span class="sr-only">love</span></span>` +
    `<span class="wsa-credit-symbols">${heart}<span>by</span>` +
    `<img class="wsa-on-light" src="/brand/sign-color.svg" alt=""><img class="wsa-on-dark" src="/brand/sign-white.svg" alt=""></span>` +
    (withName ? `<span class="wsa-credit-name">WS Agency</span>` : '') +
    `</a>`
  );
}

export function symbolsHtml(appearance: 'light' | 'dark' | 'auto'): string {
  return (
    `<a class="wsa-brand wsa-credit" data-identity="original" data-appearance="${appearance}" href="https://ws.agency/" aria-label="Made with love by WS Agency">` +
    `<span class="wsa-credit-symbols">${heart}` +
    `<img class="wsa-on-light" src="/brand/sign-color.svg" alt=""><img class="wsa-on-dark" src="/brand/sign-white.svg" alt=""></span></a>`
  );
}

export function lockupHtml(appearance: 'light' | 'dark' | 'auto'): string {
  return (
    `<a class="wsa-brand wsa-credit wsa-credit-footer" data-identity="original" data-appearance="${appearance}" href="https://ws.agency/">` +
    `<img class="wsa-on-light" src="/brand/full-color.svg" alt=""><img class="wsa-on-dark" src="/brand/full-white.svg" alt="">` +
    `<span>A project by <span class="wsa-credit-name">WS Agency</span></span></a>`
  );
}

export const creditCss = `.wsa-credit { display: inline-flex; align-items: center; flex-wrap: wrap; gap: 8px; min-height: 44px; padding: 8px 12px; color: var(--fg-primary); background: var(--bg-surface-1); border-radius: var(--radius-control); font: 500 14px/1.5 var(--font-sans); text-decoration: none; }
.wsa-credit:focus-visible { outline: 3px solid var(--focus-ring); outline-offset: 4px; }
.wsa-credit:hover .wsa-credit-name { text-decoration: underline; text-underline-offset: 4px; }
.wsa-credit-symbols { display: inline-flex; align-items: center; gap: 12px; flex: none; }
.wsa-credit img { width: auto; height: 20px; object-fit: contain; flex: none; }
.wsa-credit .wsa-heart { width: 20.48px; height: 20px; color: var(--accent-amber); flex: none; }
.wsa-credit .wsa-on-dark { display: none; }
.wsa-credit[data-appearance="dark"] .wsa-on-dark { display: inline; }
.wsa-credit[data-appearance="dark"] .wsa-on-light { display: none; }
@media (prefers-color-scheme: dark) {
  .wsa-credit[data-appearance="auto"] .wsa-on-dark { display: inline; }
  .wsa-credit[data-appearance="auto"] .wsa-on-light { display: none; }
}
.wsa-credit .sr-only { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }`;

export const linkSnippet = `<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700&family=JetBrains+Mono:wght@400;500;600&family=Manrope:wght@500;600;700;800&display=swap">
<link rel="stylesheet" href="https://design.wscommander.com/tokens.css">`;

export const htmlSnippet = `<html lang="en" class="wsc-brand" data-theme="dark" data-motion="running">
  <!-- Panels inherit every token; scope a light preview anywhere: -->
  <section class="wsc-brand wsc-glass" data-theme="light">…</section>
</html>`;

export const cssSnippet = `.wsc-row[aria-selected="true"] {
  background: var(--bg-surface-2);
  box-shadow: inset 3px 0 0 var(--accent-amber);
  transition: background var(--dur-fast) var(--ease-precision);
}
.wsc-pill { font: 500 var(--text-small)/1 var(--font-mono); font-variant-numeric: tabular-nums; }`;
