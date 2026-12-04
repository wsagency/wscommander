// Site-wide behaviour: theme, motion, tabs, copy buttons, scroll reveal, WebMCP.
import { registerWebMcpTools } from './webmcp';

registerWebMcpTools();

const root = document.documentElement;
root.classList.add('js');

const live = document.getElementById('live-region');
let announceTimer: number | undefined;

export function announce(message: string): void {
  if (!live) return;
  live.textContent = '';
  window.clearTimeout(announceTimer);
  // Clear then set so identical consecutive messages are still read.
  announceTimer = window.setTimeout(() => {
    live.textContent = message;
  }, 60);
}

function store(key: string, value: string): void {
  try {
    localStorage.setItem(key, value);
  } catch {
    /* storage unavailable: preference lasts for this page view only */
  }
}

/* ---------- Theme ---------- */
function syncThemeButtons(): void {
  const theme = root.dataset.theme === 'light' ? 'light' : 'dark';
  const next = theme === 'dark' ? 'light' : 'dark';
  document.querySelectorAll<HTMLButtonElement>('[data-theme-toggle]').forEach((btn) => {
    btn.setAttribute('aria-label', `Switch to ${next} theme`);
    btn.dataset.current = theme;
  });
  document
    .querySelector('meta[name="theme-color"]')
    ?.setAttribute('content', theme === 'dark' ? '#07090d' : '#f6f4ee');
}

document.querySelectorAll<HTMLButtonElement>('[data-theme-toggle]').forEach((btn) => {
  btn.addEventListener('click', () => {
    const next = root.dataset.theme === 'light' ? 'dark' : 'light';
    root.dataset.theme = next;
    store('wsc-theme', next);
    syncThemeButtons();
    announce(`${next === 'dark' ? 'Dark' : 'Light'} theme on`);
  });
});
syncThemeButtons();

/* ---------- Motion ---------- */
export function motionOn(): boolean {
  return root.dataset.motion !== 'off';
}

function syncMotionButtons(): void {
  const on = motionOn();
  document.querySelectorAll<HTMLButtonElement>('[data-motion-toggle]').forEach((btn) => {
    const label = on ? 'Pause motion' : 'Play motion';
    btn.setAttribute('aria-label', label);
    btn.dataset.state = on ? 'on' : 'off';
    const text = btn.querySelector('[data-motion-label]');
    if (text) text.textContent = label;
  });
}

export function setMotion(on: boolean, announceIt = true): void {
  root.dataset.motion = on ? 'on' : 'off';
  store('wsc-motion', on ? 'on' : 'off');
  syncMotionButtons();
  document.dispatchEvent(new CustomEvent('wsc:motion', { detail: { on } }));
  if (announceIt) announce(on ? 'Motion playing' : 'Motion paused');
}

document.querySelectorAll<HTMLButtonElement>('[data-motion-toggle]').forEach((btn) => {
  btn.addEventListener('click', () => setMotion(!motionOn()));
});
syncMotionButtons();

/* ---------- Tabs (WAI-ARIA tabs, automatic activation) ---------- */
export interface TabsChangeDetail {
  index: number;
  user: boolean;
}

export function activateTab(container: HTMLElement, index: number, user: boolean, focus = false): void {
  const tabs = Array.from(container.querySelectorAll<HTMLElement>(':scope [role="tab"]')).filter(
    (t) => t.closest('[data-tabs]') === container,
  );
  const tab = tabs[index];
  if (!tab) return;
  tabs.forEach((t, i) => {
    const selected = i === index;
    t.setAttribute('aria-selected', String(selected));
    t.tabIndex = selected ? 0 : -1;
    const panelId = t.getAttribute('aria-controls');
    const panel = panelId ? document.getElementById(panelId) : null;
    if (panel) panel.hidden = !selected;
  });
  if (focus) tab.focus();
  container.dispatchEvent(new CustomEvent<TabsChangeDetail>('tabs:change', { detail: { index, user } }));
  if (user && container.dataset.announce !== undefined) {
    announce(`${tab.textContent?.trim() ?? ''} tab selected`);
  }
}

document.querySelectorAll<HTMLElement>('[data-tabs]').forEach((container) => {
  const tabs = Array.from(container.querySelectorAll<HTMLElement>('[role="tab"]')).filter(
    (t) => t.closest('[data-tabs]') === container,
  );
  tabs.forEach((tab, i) => {
    tab.addEventListener('click', () => activateTab(container, i, true));
    tab.addEventListener('keydown', (e: KeyboardEvent) => {
      let next = -1;
      if (e.key === 'ArrowRight' || e.key === 'ArrowDown') next = (i + 1) % tabs.length;
      else if (e.key === 'ArrowLeft' || e.key === 'ArrowUp') next = (i - 1 + tabs.length) % tabs.length;
      else if (e.key === 'Home') next = 0;
      else if (e.key === 'End') next = tabs.length - 1;
      if (next < 0) return;
      e.preventDefault();
      activateTab(container, next, true, true);
    });
  });
});

/* ---------- Copy to clipboard ---------- */
async function copyText(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    const area = document.createElement('textarea');
    area.value = text;
    area.setAttribute('readonly', '');
    area.style.position = 'fixed';
    area.style.opacity = '0';
    document.body.appendChild(area);
    area.select();
    let ok = false;
    try {
      ok = document.execCommand('copy');
    } catch {
      ok = false;
    }
    area.remove();
    return ok;
  }
}

document.querySelectorAll<HTMLButtonElement>('[data-copy]').forEach((btn) => {
  const label = btn.querySelector<HTMLElement>('[data-copy-label]');
  const original = label?.textContent ?? '';
  btn.addEventListener('click', async () => {
    const targetId = btn.dataset.copyTarget;
    const text = btn.dataset.copyText ?? (targetId ? document.getElementById(targetId)?.textContent?.trim() : '') ?? '';
    const what = btn.dataset.copyName ?? 'Text';
    const ok = await copyText(text);
    if (label) {
      label.textContent = ok ? 'Copied' : 'Copy failed';
      window.setTimeout(() => (label.textContent = original), 2000);
    }
    btn.dataset.copied = ok ? 'true' : 'false';
    window.setTimeout(() => delete btn.dataset.copied, 2000);
    announce(ok ? `${what} copied to clipboard` : `Could not copy ${what.toLowerCase()}. Select the text and copy it manually.`);
  });
});

/* ---------- Reveal on scroll ---------- */
const revealables = document.querySelectorAll<HTMLElement>('[data-reveal]');
if ('IntersectionObserver' in window) {
  const io = new IntersectionObserver(
    (entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          entry.target.classList.add('is-visible');
          io.unobserve(entry.target);
        }
      });
    },
    { rootMargin: '0px 0px -8% 0px', threshold: 0.08 },
  );
  revealables.forEach((el) => io.observe(el));
} else {
  revealables.forEach((el) => el.classList.add('is-visible'));
}
