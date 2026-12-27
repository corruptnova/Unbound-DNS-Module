'use strict';

// Shared by every tab. Everything goes through the module's control script.
// Arguments are always single-quoted for the shell; ctl.sh validates them
// again.
const CTL = 'sh /data/adb/modules/unbound-dns/ctl.sh';

const $ = (id) => document.getElementById(id);
const numbers = new Intl.NumberFormat();
let callbackCount = 0;

function shellQuote(text) { return "'" + String(text).replace(/'/g, "'\\''") + "'"; }

// ksu.exec runs the command before it returns, and the page can neither
// draw nor react meanwhile: a restart freezes it for seconds, and the busy
// state set just before only shows at the end. ksu.spawn (KernelSU and its
// forks) runs the command in the background and reports its output lines
// and exit code as events, so the page stays live. Without spawn, the page
// draws its busy state first and then calls exec.
function exec(command) {
  const ksu = window.ksu;
  if (typeof ksu === 'undefined' || (typeof ksu.spawn !== 'function' && typeof ksu.exec !== 'function')) {
    return Promise.reject(new Error('Open this page from the KernelSU manager.'));
  }
  if (typeof ksu.spawn !== 'function') return execBlocking(ksu, command);
  // Fall back only when spawn could not start the command, never after.
  return execSpawn(ksu, command).catch((error) => {
    if (error && error.notStarted && typeof ksu.exec === 'function') return execBlocking(ksu, command);
    throw error;
  });
}

const SPAWN_LIMIT_MS = 15 * 60 * 1000;

function execSpawn(ksu, command) {
  return new Promise((resolve, reject) => {
    const name = `__unboundSp${Date.now()}_${callbackCount++}`;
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
      stdout: { emit: (event, data) => { if (event === 'data') out.push(String(data)); } },
      stderr: { emit: (event, data) => { if (event === 'data') err.push(String(data)); } },
      emit: (event, detail) => {
        if (event === 'exit') finish(Number(detail));
        // KernelSU follows a failed exit with "error"; one that comes on its
        // own means the command could not run: give a late exit a moment.
        else if (event === 'error') {
          setTimeout(() => finish((detail && detail.exitCode) || 1, String((detail && detail.message) || 'Command failed')), 500);
        }
      },
    };
    try {
      ksu.spawn(command, '[]', '{}', name);
    } catch (error) {
      settled = true;
      clearTimeout(timer);
      delete window[name];
      reject(Object.assign(new Error(String(error && error.message ? error.message : error)), { notStarted: true }));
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

async function execBlocking(ksu, command) {
  await nextPaint();
  return new Promise((resolve, reject) => {
    const callback = `__unboundCb${Date.now()}_${callbackCount++}`;
    window[callback] = (errno, stdout, stderr) => {
      delete window[callback];
      resolve({ errno, stdout: stdout || '', stderr: stderr || '' });
    };
    try {
      ksu.exec(command, '{}', callback);
    } catch (error) {
      delete window[callback];
      reject(error);
    }
  });
}

function errorText(result) {
  const message = (result.stderr || result.stdout || 'Command failed').trim().split('\n').pop();
  return message.replace(/^error:\s*/, '');
}

async function ctl(...args) {
  const result = await exec(`${CTL} ${args.map(shellQuote).join(' ')}`);
  if (result.errno !== 0) throw new Error(errorText(result));
  return result.stdout.trim();
}

async function ctlJson(...args) { return JSON.parse(await ctl(...args)); }

// For commands that answer with a JSON result even when they fail
// (settings-apply, custom-set, anchor-*): returns {ok, ...} or throws on
// a validation error that produced no JSON.
async function ctlResult(...args) {
  const result = await exec(`${CTL} ${args.map(shellQuote).join(' ')}`);
  const last = result.stdout.trim().split('\n').pop();
  try {
    return JSON.parse(last);
  } catch {
    throw new Error(errorText(result));
  }
}

// Icons from Material Icons (Apache License 2.0,
// https://github.com/google/material-design-icons), drawn inline.
const ICONS = {
  next: 'M10 6 8.59 7.41 13.17 12l-4.58 4.59L10 18l6-6z',
  close: 'M19 6.41 17.59 5 12 10.59 6.41 5 5 6.41 10.59 12 5 17.59 6.41 19 12 13.41 17.59 19 19 17.59 13.41 12z',
};
function icon(name, extraClass = '') {
  const namespace = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(namespace, 'svg');
  svg.setAttribute('class', `icon ${extraClass}`.trim());
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('aria-hidden', 'true');
  const shape = document.createElementNS(namespace, 'path');
  shape.setAttribute('d', ICONS[name]);
  svg.append(shape);
  return svg;
}

// The top app bar takes a container colour once the page scrolls under it.
addEventListener('scroll', () => {
  document.body.classList.toggle('scrolled', scrollY > 0);
}, { passive: true });

let toastTimer = null;
function toast(message, bad = false) {
  const box = $('toast');
  box.textContent = message;
  box.className = bad ? 'toast bad' : 'toast';
  box.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { box.hidden = true; }, bad ? 6000 : 2500);
}

// sinceText EPOCH: "12:04" today, "Dec 6 12:04" before.
const pad = (number) => String(number).padStart(2, '0');
function sinceText(epoch) {
  const date = new Date(epoch * 1000);
  const time = `${pad(date.getHours())}:${pad(date.getMinutes())}`;
  if (date.toDateString() === new Date().toDateString()) return time;
  return `${date.toLocaleDateString(undefined, { month: 'short', day: 'numeric' })} ${time}`;
}

function el(tag, props = {}, ...children) {
  const element = document.createElement(tag);
  for (const [name, value] of Object.entries(props)) {
    if (name === 'class') element.className = value;
    else if (name.startsWith('on')) element.addEventListener(name.slice(2), value);
    else if (value !== undefined && value !== null && value !== false) element.setAttribute(name, value === true ? '' : value);
  }
  for (const child of children) if (child !== null && child !== undefined) element.append(child);
  return element;
}

function ago(epoch) {
  if (!epoch) return 'never';
  const seconds = Math.max(0, Math.floor(Date.now() / 1000) - epoch);
  if (seconds < 90) return 'just now';
  if (seconds < 5400) return `${Math.round(seconds / 60)} min ago`;
  if (seconds < 129600) return `${Math.round(seconds / 3600)} h ago`;
  return `${Math.round(seconds / 86400)} days ago`;
}

// WebView may not show confirm() dialogs, so ask in place: first tap arms
// the button, a second tap within 4 s does it.
function confirmButton(label, onConfirm, opts = {}) {
  const idle = () => opts.text || icon('close');
  const armed = opts.armedText || 'Remove?';
  const button = el('button', { type: 'button', class: opts.class || 'icon-btn', 'aria-label': label, title: label }, idle());
  let timer = null;
  const reset = () => { button.replaceChildren(idle()); button.classList.remove('armed'); };
  button.addEventListener('click', () => {
    if (timer) {
      clearTimeout(timer);
      timer = null;
      reset();
      onConfirm();
      return;
    }
    button.textContent = armed;
    button.classList.add('armed');
    timer = setTimeout(() => { timer = null; reset(); }, 4000);
  });
  return button;
}

// "More" next to a short explanation swaps it for the full one.
for (const long of document.querySelectorAll('.long')) {
  const short = long.previousElementSibling;
  const more = el('button', { type: 'button', class: 'more', 'aria-expanded': 'false' }, 'More');
  more.addEventListener('click', (event) => {
    event.preventDefault();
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
    let answer;
    const actedBefore = acted;
    try {
      answer = await ctlJson(...args);
      if (acted !== actedBefore) { again = true; return true; }
    } catch (error) {
      for (const onFail of fails) onFail(error);
      return false;
    }
    const before = reader.value;
    reader.value = answer;
    for (const draw of draws) draw(answer, before);
    return true;
  };
  const reader = {
    value: null,
    wanted: () => Nav.page !== null && pages(Nav.page),
    draw(fn) { draws.push(fn); return reader; },
    fail(fn) { fails.push(fn); return reader; },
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
    poll() { if (!document.hidden && !acting && !running && reader.wanted()) reader.refresh(); },
    opened(path) { if (pages(path) || (once && once(path) && reader.value === null)) reader.refresh(); },
  };
  if (every) {
    setInterval(reader.poll, every);
    document.addEventListener('visibilitychange', reader.poll);
  }
  sources.push(reader);
  return reader;
}

const live = {
  status: source({
    args: ['status'], every: 3000,
    pages: (page) => ['home', 'blocking', 'activity/numbers', 'settings/about'].includes(page),
    once: (page) => page === 'home/network' || page === 'settings',
  }),
  network: source({ args: ['network'], every: 15000, pages: (page) => page === 'home' || page === 'home/network' }),
  // On Home only while recording is on.
  blocked: source({
    args: ['blocked'], every: 5000,
    pages: (page) => page === 'activity' || (page === 'home' && !!live.status.value && live.status.value.blocked_recording),
  }),
  lists: source({
    args: ['lists'],
    pages: (page) => page === 'activity' || (page.startsWith('blocking') && page !== 'blocking/apps'),
  }),
  settings: source({
    args: ['settings'],
    pages: (page) => page === 'blocking' || page === 'settings',
    once: (page) => page.startsWith('settings/'),
  }),
};

// act(ACTION, OKTEXT): run it with the progress line, one after the other,
// then read what is on screen anew (which also puts back a switch whose
// change failed). Without OKTEXT, what ACTION resolves to is said. Resolves to
// whether it worked.
let lastAction = Promise.resolve();
function act(action, okText) {
  acting++;
  document.body.classList.add('busy');
  const mine = lastAction.then(async () => {
    try {
      const said = await action();
      toast(okText || said);
      return true;
    } catch (error) {
      toast(error.message, true);
      return false;
    }
  });
  lastAction = mine.then(() => {
    acting--;
    acted++;
    if (acting) return;
    document.body.classList.remove('busy');
    for (const reader of sources) if (reader.wanted()) reader.refresh();
  });
  return mine;
}

// setNow(KEY, VALUE): one setting at once, for the switches outside Settings.
async function setNow(key, value) {
  const result = await ctlResult('settings-apply', `${key}=${value}`);
  if (!result.ok) throw new Error(result.error || 'Could not change the setting');
  return result.applied ? 'Applied' : 'Saved; used when Unbound starts';
}

// Run a slow action behind a full-screen "busy" note; one at a time.
let covered = false;
async function cover(text, action) {
  if (covered) return undefined;
  covered = true;
  acting++;
  $('busy-text').textContent = text;
  $('busy').hidden = false;
  try {
    return await action();
  } finally {
    $('busy').hidden = true;
    covered = false;
    acting--;
  }
}

const count = (number, one, many = `${one}s`) => `${numbers.format(number)} ${number === 1 ? one : many}`;
const loadedNow = (page) => document.querySelector(`[data-page="${page}"]`).classList.remove('loading');
