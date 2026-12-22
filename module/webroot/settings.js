'use strict';

const KEYS = ['RESOLVER', 'CACHE_SIZE', 'CACHE_MIN_TTL', 'CACHE_MAX_TTL', 'PREFETCH', 'SERVE_EXPIRED',
  'CACHE_KEEP', 'THREADS', 'DNSSEC', 'DNSSEC_PERMISSIVE', 'QNAME_MIN', 'REBIND_PROTECT', 'UPSTREAM_IPV6',
  'LOCAL_NAMES', 'BLOCK_ANSWER', 'LOG_LEVEL', 'NETWORK_FALLBACK', 'NOTIFY', 'HIDE_SNI', 'BLOCK_DOH'];

const form = $('settings-form');
let loaded = null; // last state read from ctl.sh: {settings, forwarders, anchor, ...}

function field(k) { return form.elements[k]; }

function readForm() {
  const v = {};
  for (const k of KEYS) {
    const f = field(k);
    if (f instanceof RadioNodeList) v[k] = f.value;
    else if (f.type === 'checkbox') v[k] = f.checked ? '1' : '0';
    else v[k] = String(f.value).trim();
  }
  return v;
}

function writeForm(s) {
  for (const k of KEYS) {
    const f = field(k);
    if (f instanceof RadioNodeList) f.value = s[k];
    else if (f.type === 'checkbox') f.checked = s[k] === '1';
    else f.value = s[k];
  }
}

// "address tls-name" lines <-> ctl.sh's "address#tls-name" items.
function forwardersFromText(text) {
  return text.split('\n').map((l) => l.trim()).filter(Boolean).map((l) => {
    if (l.includes('#')) return l.replace(/\s+/g, '');
    const [addr, name] = l.split(/\s+/);
    return name ? `${addr}#${name}` : addr;
  });
}
const forwardersToText = (list) => list.map((f) => f.replace('#', ' ')).join('\n');

function changes() {
  if (!loaded) return [];
  const cur = readForm();
  const out = KEYS.filter((k) => cur[k] !== loaded.settings[k]).map((k) => `${k}=${cur[k]}`);
  if (cur.RESOLVER === 'custom') {
    const fw = forwardersFromText($('forwarders').value);
    if (fw.join(',') !== loaded.forwarders.join(',')) out.push(`FORWARDERS=${fw.join(',')}`);
  }
  return out;
}

function refreshUi() {
  const cur = readForm();
  const c = changes();
  $('apply-bar').hidden = c.length === 0;
  $('apply-summary').textContent = `${c.length} unsaved change${c.length === 1 ? '' : 's'}`;
  $('custom-servers').hidden = cur.RESOLVER !== 'custom';
  field('DNSSEC_PERMISSIVE').disabled = cur.DNSSEC !== '1';
  field('HIDE_SNI').disabled = cur.RESOLVER === 'recursive';
  $('dnssec-off-warning').hidden = cur.DNSSEC === '1';
}

function renderAnchor(a) {
  const keys = (a.keys || []).map((k) => `${k.id}${k.state ? ` (${k.state.toLowerCase()})` : ''}`);
  const when = a.last_success ? `last confirmed ${ago(a.last_success)}`
    : (a.modified ? `file changed ${ago(a.modified)}` : 'not checked yet');
  $('anchor-status').textContent = keys.length
    ? `Root keys ${keys.join(', ')} · ${when}`
    : 'No root key found. Use "Reset to built-in".';
}

function showError(msg) {
  const e = $('apply-error');
  e.textContent = msg;
  e.hidden = false;
  window.scrollTo({ top: 0, behavior: 'smooth' });
}

async function load() {
  loaded = await ctlJson('settings');
  writeForm(loaded.settings);
  $('forwarders').value = forwardersToText(loaded.forwarders);
  renderAnchor(loaded.anchor);
  $('apps-count').textContent = `${loaded.apps ? `${loaded.apps} app${loaded.apps === 1 ? '' : 's'}` : 'None'}. For apps that break when something is blocked.`;
  refreshUi();
}

// Run a slow action behind a full-screen "busy" note; one at a time.
let running = false;
async function busy(text, fn) {
  if (running) return undefined;
  running = true;
  $('busy-text').textContent = text;
  $('busy').hidden = false;
  try {
    return await fn();
  } finally {
    $('busy').hidden = true;
    running = false;
  }
}

// Run a ctl.sh action that answers with {ok, ...} behind the busy overlay,
// re-read the settings before the overlay goes away (so nothing the user
// types afterwards gets overwritten), then report the result: true, false
// (tried and failed, e.g. rolled back) or 'refused' (nothing was changed).
// reread, if given, also runs before the overlay goes, unless refused.
async function act(text, args, okText, reread) {
  $('apply-error').hidden = true;
  let r;
  try {
    r = await busy(text, async () => {
      let refused = true;
      try {
        const res = await ctlResult(...args);
        refused = false;
        return res;
      } finally {
        await load().catch(() => {});
        if (reread && !refused) await reread();
      }
    });
  } catch (e) {
    showError(e.message.replace(/^error: /, ''));
    return 'refused';
  }
  if (r === undefined) return false;
  if (r.ok) toast(typeof okText === 'function' ? okText(r) : okText);
  else showError(r.error || 'Not applied.');
  return r.ok;
}

// Settings only the supervisor reads apply without restarting Unbound.
const NO_RESTART = ['NOTIFY', 'CACHE_KEEP', 'LOCAL_NAMES', 'NETWORK_FALLBACK'];

async function apply() {
  const c = changes();
  if (!c.length) return;
  const restart = c.some((kv) => !NO_RESTART.includes(kv.split('=')[0]));
  await act(restart ? 'Applying…' : 'Saving…', ['settings-apply', ...c],
    (r) => (r.applied ? 'Applied' : 'Saved; used when Unbound starts'));
}

async function loadCustom() {
  try {
    $('custom-conf').value = await ctl('custom-get');
  } catch (e) {
    toast(e.message, true);
  }
}

async function saveCustom() {
  const text = $('custom-conf').value || '\n';
  const b64 = btoa(unescape(encodeURIComponent(text)));
  await act('Saving custom.conf…', ['custom-set', b64],
    (r) => (r.applied ? 'custom.conf applied' : 'custom.conf saved'),
    // After a rollback this shows the restored file. A refused draft stays
    // in the editor, to be corrected (act does not reread when it is refused).
    loadCustom);
}

// --- backup and restore ------------------------------------------------------

const count = (n, one, many) => `${n} ${n === 1 ? one : many}`;

function backupInfo(b) {
  const line = (label, text) => el('div', {}, el('b', {}, `${label}: `), text);
  const info = el('div', { class: 'backup-info small' });
  if (b.saved) info.append(line('Saved', `${sinceText(b.saved)}${b.module ? `, module ${b.module}` : ''}`));
  info.append(line('Resolver', b.resolver_label));
  if (b.servers.length) info.append(line('Your servers', b.servers.join(', ')));
  info.append(line('Blocklists', b.lists.join(', ') || 'none'));
  if (b.local.length) info.append(line('Local lists', b.local.join(', ')));
  info.append(line('Domains', `${b.allow} allowed, ${b.block} blocked`));
  info.append(line('Apps without blocking', String(b.apps)));
  info.append(line('custom.conf', b.custom ? 'these lines, comments left out' : 'nothing set'));
  // Shown because any app that can write to Download could have put them there.
  if (b.custom) {
    const more = b.custom_more ? `\n… and ${count(b.custom_more, 'more line', 'more lines')}` : '';
    info.append(el('pre', { class: 'backup-custom' }, b.custom_lines.join('\n') + more));
  }
  if (b.notes.length) {
    info.append(el('div', { class: 'notice warn' }, 'Not everything in it can be used:',
      ...b.notes.map((n) => el('div', {}, `• ${n}`))));
  }
  info.append(el('div', { class: 'muted' }, 'Restoring replaces all of this on this phone. Lists it has no copy of are downloaded afterwards.'));
  return info;
}

async function toggleBackup(name, li, btn) {
  const open = li.querySelector('.backup-info');
  if (open) {
    open.remove();
    btn.textContent = 'Show';
    return;
  }
  btn.disabled = true;
  try {
    const b = await ctlJson('backup-show', name);
    const info = backupInfo(b);
    info.append(confirmButton(`Restore ${name}`, () => restoreBackup(b),
      { class: 'btn', text: 'Restore', armedText: 'Tap again to replace' }));
    li.append(info);
    btn.textContent = 'Hide';
  } catch (e) {
    toast(e.message, true);
  } finally {
    btn.disabled = false;
  }
}

// The checksum goes along: only the file that was shown is restored.
async function restoreBackup(b) {
  const ok = await act('Restoring…', ['backup-restore', b.name, b.id],
    (r) => (r.applied ? 'Restored' : 'Restored; used when Unbound starts'), loadCustom);
  if (ok === true) await loadBackups();     // closes what was shown
}

function backupRow(b) {
  const li = el('li', { class: 'backup' });
  const btn = el('button', { type: 'button', class: 'link-btn', 'aria-label': `Show or hide ${b.name}` }, 'Show');
  btn.addEventListener('click', () => toggleBackup(b.name, li, btn));
  li.append(el('div', { class: 'item-main' }, el('div', { class: 'item-title' }, b.name),
    el('div', { class: 'item-sub' }, b.size < 1048576 ? `${Math.max(1, Math.round(b.size / 1024))} KB` : `${(b.size / 1048576).toFixed(1)} MB`)), btn);
  return li;
}

async function loadBackups() {
  try {
    const r = await ctlJson('backups');
    $('backups').replaceChildren(...r.backups.map(backupRow));
    $('backups-empty').textContent = 'No backups in Download.';
    $('backups-empty').hidden = r.backups.length > 0;
  } catch (e) {
    $('backups-empty').textContent = e.message;
  }
}

async function saveBackup() {
  const ok = await act('Saving a backup…', ['backup-save'], (r) => {
    $('backup-skipped').hidden = !r.skipped.length;
    $('backup-skipped').textContent = `${count(r.skipped.length, 'local list', 'local lists')} left out, too big or with an unusual name: ${r.skipped.join(', ')}`;
    return 'Saved to Download';
  });
  if (ok === true) await loadBackups();
}

function init() {
  form.addEventListener('input', refreshUi);
  form.addEventListener('change', refreshUi);
  form.addEventListener('submit', (e) => e.preventDefault());
  $('apply-btn').addEventListener('click', apply);
  $('discard-btn').addEventListener('click', () => {
    writeForm(loaded.settings);
    $('forwarders').value = forwardersToText(loaded.forwarders);
    refreshUi();
  });
  $('anchor-update').addEventListener('click', () => act('Checking the trust anchor with IANA…',
    ['anchor-update'], (r) => (r.changed === false ? 'The trust anchor is up to date' : 'Trust anchor updated')));
  $('anchor-reset-slot').replaceWith(confirmButton('Reset to built-in',
    () => act('Restoring the built-in trust anchor…', ['anchor-reset'], 'Built-in trust anchor restored'),
    { class: 'btn', text: 'Reset to built-in', armedText: 'Tap again to reset' }));
  $('defaults-slot').replaceWith(confirmButton('Restore all defaults',
    () => act('Restoring defaults…', ['settings-reset'], 'All settings are back to their defaults'),
    { class: 'btn', text: 'Restore all defaults', armedText: 'Tap again to restore' }));
  $('advanced').addEventListener('toggle', (e) => { if (e.target.open) loadCustom(); });
  $('custom-save').addEventListener('click', saveCustom);
  $('backup-save').addEventListener('click', saveBackup);
  loadBackups();
  load().catch((e) => showError(e.message));
}

init();
