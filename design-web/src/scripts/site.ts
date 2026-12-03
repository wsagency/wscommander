// Client behaviour for design.wscommander.com. Theme and motion are first set by
// the inline script in <head>; this module wires the controls and specimens.

export {};

const root = document.documentElement;
const announcer = document.getElementById('announcer');
let toastTimer: number | undefined;

function announce(message: string): void {
  if (!announcer) return;
  announcer.textContent = '';
  // Re-set on the next frame so repeated identical messages are announced again.
  requestAnimationFrame(() => {
    announcer.textContent = message;
    announcer.classList.add('is-visible');
    window.clearTimeout(toastTimer);
    toastTimer = window.setTimeout(() => announcer.classList.remove('is-visible'), 2400);
  });
}

function store(key: string, value: string): void {
  try {
    localStorage.setItem(key, value);
  } catch {
    /* storage unavailable: the choice lasts for this page view only */
  }
}

/* ── Theme ─────────────────────────────────────────────────────────────── */
const themeBtn = document.getElementById('theme-toggle');
function syncTheme(): void {
  const light = root.dataset.theme === 'light';
  themeBtn?.setAttribute('aria-pressed', String(light));
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', light ? '#f6f4ee' : '#07090d');
}
themeBtn?.addEventListener('click', () => {
  const next = root.dataset.theme === 'light' ? 'dark' : 'light';
  root.dataset.theme = next;
  store('wsc-theme', next);
  syncTheme();
});
syncTheme();

/* ── Motion ────────────────────────────────────────────────────────────── */
const motionBtn = document.getElementById('motion-toggle');
const motionStatus = document.getElementById('motion-status');
const motionListeners: Array<(running: boolean) => void> = [];
const motionRunning = (): boolean => root.dataset.motion !== 'paused';

function syncMotion(): void {
  const running = motionRunning();
  motionBtn?.setAttribute('aria-pressed', String(!running));
  if (motionStatus) motionStatus.textContent = running ? 'running' : 'paused';
  motionListeners.forEach((fn) => fn(running));
}
motionBtn?.addEventListener('click', () => {
  const next = motionRunning() ? 'paused' : 'running';
  root.dataset.motion = next;
  store('wsc-motion', next);
  syncMotion();
  announce(next === 'paused' ? 'Motion paused' : 'Motion playing');
});

/* ── Clipboard ─────────────────────────────────────────────────────────── */
async function writeClipboard(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    const ta = document.createElement('textarea');
    ta.value = text;
    ta.setAttribute('readonly', '');
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.select();
    const ok = document.execCommand('copy');
    ta.remove();
    return ok;
  }
}

document.addEventListener('click', async (event) => {
  const btn = (event.target as Element | null)?.closest<HTMLElement>('[data-copy], [data-copy-target], [data-copy-url]');
  if (!btn) return;
  const label = btn.dataset.copyLabel ?? 'Text';
  let text: string | null = null;
  try {
    if (btn.dataset.copy !== undefined) text = btn.dataset.copy;
    else if (btn.dataset.copyTarget) text = document.querySelector(btn.dataset.copyTarget)?.textContent ?? null;
    else if (btn.dataset.copyUrl) {
      const res = await fetch(btn.dataset.copyUrl);
      if (!res.ok) throw new Error(String(res.status));
      text = await res.text();
    }
  } catch {
    text = null;
  }
  const ok = text !== null && (await writeClipboard(text));
  announce(ok ? `Copied ${label} to clipboard` : `Could not copy ${label}`);
  if (ok) {
    btn.classList.add('is-copied');
    window.setTimeout(() => btn.classList.remove('is-copied'), 1200);
  }
});

/* ── Section nav: mark the section in view ─────────────────────────────── */
const navLinks = new Map<string, HTMLAnchorElement>();
document.querySelectorAll<HTMLAnchorElement>('[data-nav]').forEach((a) => navLinks.set(a.dataset.nav!, a));
if ('IntersectionObserver' in window) {
  const io = new IntersectionObserver(
    (entries) => {
      entries.forEach((e) => {
        if (!e.isIntersecting) return;
        navLinks.forEach((a) => a.removeAttribute('aria-current'));
        navLinks.get(e.target.id)?.setAttribute('aria-current', 'true');
      });
    },
    { rootMargin: '-40% 0px -55% 0px' },
  );
  navLinks.forEach((_, id) => {
    const el = document.getElementById(id);
    if (el) io.observe(el);
  });
}

/* ── Typography: ticking tabular counters ──────────────────────────────── */
const ticker = document.querySelector('[data-ticker]');
if (ticker) {
  let timer: number | undefined;
  const fmt = new Intl.NumberFormat('en-US');
  const tick = () => {
    const pct = 10 + Math.floor(Math.random() * 90);
    const rate = 800 + Math.floor(Math.random() * 2400);
    const ms = 90 + Math.floor(Math.random() * 900);
    ticker.querySelectorAll<HTMLElement>('[data-tick="pct"]').forEach((el) => (el.textContent = `${pct}%`));
    ticker.querySelectorAll<HTMLElement>('[data-tick="rate"]').forEach((el) => (el.textContent = fmt.format(rate)));
    ticker.querySelectorAll<HTMLElement>('[data-tick="ms"]').forEach((el) => (el.textContent = String(ms)));
  };
  motionListeners.push((running) => {
    window.clearInterval(timer);
    timer = running ? window.setInterval(tick, 160) : undefined;
  });
}

/* ── Glass lab ─────────────────────────────────────────────────────────── */
const win = document.getElementById('glass-window');
const blur = document.getElementById('blur-range') as HTMLInputElement | null;
const sat = document.getElementById('sat-range') as HTMLInputElement | null;
const spec = document.getElementById('specular-check') as HTMLInputElement | null;
const glassValue = document.getElementById('glass-value');
function syncGlass(): void {
  if (!win || !blur || !sat) return;
  const value = `blur(${blur.value}px) saturate(${sat.value}%)`;
  win.style.setProperty('--lab-filter', value);
  win.classList.toggle('no-specular', spec ? !spec.checked : false);
  if (glassValue) glassValue.textContent = value;
}
[blur, sat, spec].forEach((el) => el?.addEventListener('input', syncGlass));

/* ── Icon inspector ────────────────────────────────────────────────────── */
type IconData = { id: string; name: string; tag: string; file: string; note: string };
const iconJson = document.getElementById('icon-data')?.textContent;
const iconList: IconData[] = iconJson ? JSON.parse(iconJson) : [];
document.querySelectorAll<HTMLButtonElement>('.dock__item').forEach((btn) => {
  btn.addEventListener('click', () => {
    const icon = iconList.find((i) => i.id === btn.dataset.icon);
    if (!icon) return;
    document.querySelectorAll('.dock__item').forEach((b) => b.setAttribute('aria-pressed', String(b.getAttribute('data-icon') === icon.id)));
    document.querySelectorAll<HTMLImageElement>('[data-inspector-img]').forEach((img, i) => {
      img.src = icon.file;
      img.alt = `${icon.name} icon on a ${i === 0 ? 'light' : 'dark'} background`;
    });
    const set = (sel: string, text: string) => {
      const el = document.querySelector(sel);
      if (el) el.textContent = text;
    };
    set('[data-inspector-name]', icon.name);
    set('[data-inspector-tag]', icon.tag);
    set('[data-inspector-note]', icon.note);
    const link = document.querySelector<HTMLAnchorElement>('[data-inspector-link]');
    if (link) {
      link.href = icon.file;
      link.textContent = icon.file;
    }
    announce(`Showing ${icon.name} finish`);
  });
});

/* ── Dual-pane listboxes ───────────────────────────────────────────────── */
document.querySelectorAll<HTMLElement>('[data-pane]').forEach((list) => {
  const options = Array.from(list.querySelectorAll<HTMLElement>('[role="option"]'));
  const select = (idx: number) => {
    const i = Math.max(0, Math.min(options.length - 1, idx));
    options.forEach((o, j) => o.setAttribute('aria-selected', String(j === i)));
    list.setAttribute('aria-activedescendant', options[i]!.id);
    options[i]!.scrollIntoView({ block: 'nearest' });
  };
  const current = () => options.findIndex((o) => o.getAttribute('aria-selected') === 'true');
  list.addEventListener('keydown', (e) => {
    const map: Record<string, number> = { ArrowDown: current() + 1, ArrowUp: current() - 1, Home: 0, End: options.length - 1 };
    if (e.key in map) {
      e.preventDefault();
      select(map[e.key]!);
    }
  });
  options.forEach((o, i) => o.addEventListener('click', () => select(i)));
});

/* ── Operations queue ──────────────────────────────────────────────────── */
const opRow = document.getElementById('op-row');
const opRestore = document.getElementById('op-restore');
const opState = document.getElementById('op-state');
const pauseBtn = document.querySelector<HTMLButtonElement>('[data-op="pause"]');
const pillText = document.getElementById('pill-text');
const defaultState = opState?.textContent ?? '';
function setOp(state: 'running' | 'paused' | 'cancelled'): void {
  opRow?.setAttribute('data-state', state);
  pauseBtn?.setAttribute('aria-pressed', String(state === 'paused'));
  if (opState) opState.textContent = state === 'running' ? defaultState : state === 'paused' ? 'Paused · 3.16 GB of 4.21 GB' : 'Cancelled · partial file removed';
  if (pillText) pillText.textContent = state === 'running' ? '75% · 19,9 MB/s' : state === 'paused' ? '75% · paused' : 'Cancelled';
}
document.querySelectorAll<HTMLButtonElement>('[data-op]').forEach((btn) => {
  btn.addEventListener('click', () => {
    switch (btn.dataset.op) {
      case 'run':
        setOp('running');
        announce('Run Now: transfer running');
        break;
      case 'pause': {
        const paused = btn.getAttribute('aria-pressed') !== 'true';
        setOp(paused ? 'paused' : 'running');
        announce(paused ? 'Transfer paused' : 'Transfer resumed');
        break;
      }
      case 'cancel':
        setOp('cancelled');
        announce('Transfer cancelled');
        break;
      case 'dismiss':
        if (opRow) opRow.hidden = true;
        if (opRestore) {
          opRestore.hidden = false;
          opRestore.focus();
        }
        announce('Removed from queue');
        break;
    }
  });
});
opRestore?.addEventListener('click', () => {
  if (opRow) opRow.hidden = false;
  opRestore.hidden = true;
  setOp('running');
  document.querySelector<HTMLButtonElement>('[data-op="run"]')?.focus();
  announce('Demo row restored');
});

/* ── Command palette filter ────────────────────────────────────────────── */
const paletteInput = document.getElementById('palette-input') as HTMLInputElement | null;
const paletteItems = Array.from(document.querySelectorAll<HTMLLIElement>('#palette-list li'));
const paletteCount = document.getElementById('palette-count');
let paletteTimer: number | undefined;
paletteInput?.addEventListener('input', () => {
  const q = paletteInput.value.trim().toLowerCase();
  let shown = 0;
  paletteItems.forEach((li) => {
    const match = !q || (li.textContent ?? '').toLowerCase().includes(q);
    li.hidden = !match;
    li.classList.remove('is-first');
    if (match && shown++ === 0) li.classList.add('is-first');
  });
  const msg = shown === 1 ? '1 command' : `${shown} commands`;
  if (paletteCount) paletteCount.textContent = msg;
  window.clearTimeout(paletteTimer);
  paletteTimer = window.setTimeout(() => announce(msg), 500);
});
window.addEventListener('keydown', (e) => {
  if (e.metaKey && e.shiftKey && e.key.toLowerCase() === 'p' && paletteInput) {
    e.preventDefault();
    paletteInput.focus();
  }
});

/* ── Tabs (APG automatic activation) ───────────────────────────────────── */
document.querySelectorAll<HTMLElement>('[data-tabs]').forEach((wrap) => {
  const tabs = Array.from(wrap.querySelectorAll<HTMLButtonElement>('[role="tab"]'));
  const activate = (i: number) => {
    tabs.forEach((t, j) => {
      const on = i === j;
      t.setAttribute('aria-selected', String(on));
      t.tabIndex = on ? 0 : -1;
      const panel = document.getElementById(t.getAttribute('aria-controls')!);
      if (panel) panel.hidden = !on;
    });
    tabs[i]!.focus();
  };
  tabs.forEach((tab, i) => {
    tab.addEventListener('click', () => activate(i));
    tab.addEventListener('keydown', (e) => {
      const n = tabs.length;
      const map: Record<string, number> = { ArrowRight: (i + 1) % n, ArrowLeft: (i - 1 + n) % n, Home: 0, End: n - 1 };
      if (e.key in map) {
        e.preventDefault();
        activate(map[e.key]!);
      }
    });
  });
});

syncMotion();
