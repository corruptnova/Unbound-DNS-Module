'use strict';

// Shared by every tab. Everything goes through the module's control script.
// Arguments are always single-quoted for the shell; ctl.sh validates them
// again.
const CTL = 'sh /data/adb/modules/unbound-dns/ctl.sh';

const $ = (id) => document.getElementById(id);
const nf = new Intl.NumberFormat();
let cbSeq = 0;

function shq(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'"; }

// ksu.exec runs the command before it returns, and the page can neither
// draw nor react meanwhile: a restart freezes it for seconds, and the busy
// state set just before only shows at the end. ksu.spawn (KernelSU and its
// forks) runs the command in the background and reports its output lines
// and exit code as events, so the page stays live. Without spawn, the page
// draws its busy state first and then calls exec.
function exec(cmd) {
  const ksu = window.ksu;
  if (typeof ksu === 'undefined' || (typeof ksu.spawn !== 'function' && typeof ksu.exec !== 'function')) {
    return Promise.reject(new Error('Open this page from the KernelSU manager.'));
  }
  if (typeof ksu.spawn !== 'function') return execBlocking(ksu, cmd);
  // Fall back only when spawn could not start the command, never after.
  return execSpawn(ksu, cmd).catch((e) => {
    if (e && e.notStarted && typeof ksu.exec === 'function') return execBlocking(ksu, cmd);
    throw e;
  });
}

const SPAWN_LIMIT_MS = 15 * 60 * 1000;

function execSpawn(ksu, cmd) {
  return new Promise((resolve, reject) => {
    const name = `__unboundSp${Date.now()}_${cbSeq++}`;
    const out = [];
    const err = [];
    let settled = false;
    let timer;
    const finish = (errno, extra) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      delete window[name];
      resolve({ errno, stdout: out.join('\n'), stderr: err.join('\n') || extra || '' });
    };
    timer = setTimeout(() => finish(124, 'No answer from the command.'), SPAWN_LIMIT_MS);
    window[name] = {
      stdout: { emit: (ev, d) => { if (ev === 'data') out.push(String(d)); } },
      stderr: { emit: (ev, d) => { if (ev === 'data') err.push(String(d)); } },
      emit: (ev, arg) => {
        if (ev === 'exit') finish(Number(arg));
        // KernelSU follows a failed exit with "error"; one that comes on its
        // own means the command could not run: give a late exit a moment.
        else if (ev === 'error') {
          setTimeout(() => finish((arg && arg.exitCode) || 1, String((arg && arg.message) || 'Command failed')), 500);
        }
      },
    };
    try {
      ksu.spawn(cmd, '[]', '{}', name);
    } catch (e) {
      settled = true;
      clearTimeout(timer);
      delete window[name];
      reject(Object.assign(new Error(String(e && e.message ? e.message : e)), { notStarted: true }));
    }
  });
}

// Resolves once the page has drawn what is pending (or after 100 ms, when
// it is not being drawn at all).
function nextPaint() {
  return new Promise((resolve) => {
    let done = false;
    const go = () => { if (!done) { done = true; resolve(); } };
    requestAnimationFrame(() => requestAnimationFrame(go));
    setTimeout(go, 100);
  });
}

async function execBlocking(ksu, cmd) {
  await nextPaint();
  return new Promise((resolve, reject) => {
    const cb = `__unboundCb${Date.now()}_${cbSeq++}`;
    window[cb] = (errno, stdout, stderr) => {
      delete window[cb];
      resolve({ errno, stdout: stdout || '', stderr: stderr || '' });
    };
    try {
      ksu.exec(cmd, '{}', cb);
    } catch (e) {
      delete window[cb];
      reject(e);
    }
  });
}

function errorText(r) {
  const msg = (r.stderr || r.stdout || 'Command failed').trim().split('\n').pop();
  return msg.replace(/^error:\s*/, '');
}

async function ctl(...args) {
  const r = await exec(`${CTL} ${args.map(shq).join(' ')}`);
  if (r.errno !== 0) throw new Error(errorText(r));
  return r.stdout.trim();
}

async function ctlJson(...args) { return JSON.parse(await ctl(...args)); }

// For commands that answer with a JSON result even when they fail
// (settings-apply, custom-set, anchor-*): returns {ok, ...} or throws on
// a validation error that produced no JSON.
async function ctlResult(...args) {
  const r = await exec(`${CTL} ${args.map(shq).join(' ')}`);
  const last = r.stdout.trim().split('\n').pop();
  try {
    return JSON.parse(last);
  } catch {
    throw new Error(errorText(r));
  }
}

// Icons from Material Icons (Apache License 2.0,
// https://github.com/google/material-design-icons), drawn inline.
const ICONS = {
  next: 'M10 6 8.59 7.41 13.17 12l-4.58 4.59L10 18l6-6z',
  close: 'M19 6.41 17.59 5 12 10.59 6.41 5 5 6.41 10.59 12 5 17.59 6.41 19 12 13.41 17.59 19 19 17.59 13.41 12z',
};
function icon(name, cls = '') {
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  svg.setAttribute('class', `icon ${cls}`.trim());
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('aria-hidden', 'true');
  const p = document.createElementNS(ns, 'path');
  p.setAttribute('d', ICONS[name]);
  svg.append(p);
  return svg;
}

// The top app bar takes a container colour once the page scrolls under it.
addEventListener('scroll', () => {
  document.body.classList.toggle('scrolled', scrollY > 0);
}, { passive: true });

let toastTimer = null;
function toast(msg, bad = false) {
  const t = $('toast');
  t.textContent = msg;
  t.className = bad ? 'toast bad' : 'toast';
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.hidden = true; }, bad ? 6000 : 2500);
}

// sinceText EPOCH: "12:04" today, "Dec 6 12:04" before.
const pad = (n) => String(n).padStart(2, '0');
function sinceText(epoch) {
  const d = new Date(epoch * 1000);
  const t = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  if (d.toDateString() === new Date().toDateString()) return t;
  return `${d.toLocaleDateString(undefined, { month: 'short', day: 'numeric' })} ${t}`;
}

function el(tag, props = {}, ...children) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (k === 'class') e.className = v;
    else if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else if (v !== undefined && v !== null && v !== false) e.setAttribute(k, v === true ? '' : v);
  }
  for (const c of children) if (c !== null && c !== undefined) e.append(c);
  return e;
}

function ago(ts) {
  if (!ts) return 'never';
  const s = Math.max(0, Math.floor(Date.now() / 1000) - ts);
  if (s < 90) return 'just now';
  if (s < 5400) return `${Math.round(s / 60)} min ago`;
  if (s < 129600) return `${Math.round(s / 3600)} h ago`;
  return `${Math.round(s / 86400)} days ago`;
}

// WebView may not show confirm() dialogs, so ask in place: first tap arms
// the button, a second tap within 4 s does it.
function confirmButton(label, onConfirm, opts = {}) {
  const idle = () => opts.text || icon('close');
  const armed = opts.armedText || 'Remove?';
  const b = el('button', { type: 'button', class: opts.class || 'icon-btn', 'aria-label': label, title: label }, idle());
  let timer = null;
  const reset = () => { b.replaceChildren(idle()); b.classList.remove('armed'); };
  b.addEventListener('click', () => {
    if (timer) {
      clearTimeout(timer);
      timer = null;
      reset();
      onConfirm();
      return;
    }
    b.textContent = armed;
    b.classList.add('armed');
    timer = setTimeout(() => { timer = null; reset(); }, 4000);
  });
  return b;
}

// "More" next to a short explanation swaps it for the full one.
for (const long of document.querySelectorAll('.long')) {
  const short = long.previousElementSibling;
  const more = el('button', { type: 'button', class: 'more', 'aria-expanded': 'false' }, 'More');
  more.addEventListener('click', (ev) => {
    ev.preventDefault();
    long.hidden = !long.hidden;
    short.hidden = !long.hidden;
    more.textContent = long.hidden ? 'More' : 'Less';
    more.setAttribute('aria-expanded', String(!long.hidden));
  });
  long.after(' ', more);
}

// --- what the module says ----------------------------------------------------
// Each read is a root command on the phone, so only what is on screen is
// read. source() makes one reader:
//   args   the ctl.sh command, which answers with JSON
//   pages  (path) => true on the pages that show it: read when one opens
//   every  read again that often (ms) while one is open
//   once   (path) => true on pages that need it, but not anew each time
// draw(fn) and fail(fn) say who shows it. One read at a time: a slow one (a
// big blocklist loading) is not joined by the next; one asked for meanwhile
// follows when it ends.
const sources = [];
let acting = 0; // actions under way or waiting: no polls meanwhile
let acted = 0;  // actions done: an answer from before the last is out of date

function source({ args, pages, every, once }) {
  const draws = [];
  const fails = [];
  let running = null;
  let again = false;
  const read = async () => {
    let v;
    const then = acted;
    try {
      v = await ctlJson(...args);
      if (acted !== then) { again = true; return true; }
    } catch (e) {
      for (const f of fails) f(e);
      return false;
    }
    const before = s.value;
    s.value = v;
    for (const f of draws) f(v, before);
    return true;
  };
  const s = {
    value: null,
    wanted: () => Nav.page !== null && pages(Nav.page),
    draw(fn) { draws.push(fn); return s; },
    fail(fn) { fails.push(fn); return s; },
    // Resolves to whether the last read worked.
    refresh() {
      if (running) { again = true; return running; }
      running = (async () => {
        let ok;
        do { again = false; ok = await read(); } while (again);
        return ok;
      })().finally(() => { running = null; });
      return running;
    },
    poll() { if (!document.hidden && !acting && !running && s.wanted()) s.refresh(); },
    opened(path) { if (pages(path) || (once && once(path) && s.value === null)) s.refresh(); },
  };
  if (every) {
    setInterval(s.poll, every);
    document.addEventListener('visibilitychange', s.poll);
  }
  sources.push(s);
  return s;
}

const live = {
  status: source({
    args: ['status'], every: 3000,
    pages: (p) => ['home', 'blocking', 'activity/numbers', 'settings/about'].includes(p),
    once: (p) => p === 'home/network' || p === 'settings',
  }),
  network: source({ args: ['network'], every: 15000, pages: (p) => p === 'home' || p === 'home/network' }),
  // On Home only while recording is on.
  blocked: source({
    args: ['blocked'], every: 5000,
    pages: (p) => p === 'activity' || (p === 'home' && !!live.status.value && live.status.value.blocked_recording),
  }),
  lists: source({
    args: ['lists'],
    pages: (p) => p === 'activity' || (p.startsWith('blocking') && p !== 'blocking/apps'),
  }),
  settings: source({
    args: ['settings'],
    pages: (p) => p === 'blocking' || p === 'settings',
    once: (p) => p.startsWith('settings/'),
  }),
};

// act(FN, OKTEXT): run an action with the progress line, one after the other,
// then read what is on screen anew (which also puts back a switch whose
// change failed). Without OKTEXT, what FN resolves to is said. Resolves to
// whether it worked.
let lastAction = Promise.resolve();
function act(fn, okText) {
  acting++;
  document.body.classList.add('busy');
  const mine = lastAction.then(async () => {
    try {
      const said = await fn();
      toast(okText || said);
      return true;
    } catch (e) {
      toast(e.message, true);
      return false;
    }
  });
  lastAction = mine.then(() => {
    acting--;
    acted++;
    if (acting) return;
    document.body.classList.remove('busy');
    for (const s of sources) if (s.wanted()) s.refresh();
  });
  return mine;
}

// setNow(KEY, VALUE): one setting at once, for the switches outside Settings.
async function setNow(key, value) {
  const r = await ctlResult('settings-apply', `${key}=${value}`);
  if (!r.ok) throw new Error(r.error || 'Could not change the setting');
  return r.applied ? 'Applied' : 'Saved; used when Unbound starts';
}

// Run a slow action behind a full-screen "busy" note; one at a time.
let covered = false;
async function cover(text, fn) {
  if (covered) return undefined;
  covered = true;
  acting++;
  $('busy-text').textContent = text;
  $('busy').hidden = false;
  try {
    return await fn();
  } finally {
    $('busy').hidden = true;
    covered = false;
    acting--;
  }
}

const count = (n, one, many = `${one}s`) => `${nf.format(n)} ${n === 1 ? one : many}`;
const loadedNow = (page) => document.querySelector(`[data-page="${page}"]`).classList.remove('loading');
