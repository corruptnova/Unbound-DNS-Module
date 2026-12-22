'use strict';

const PRESETS = [
  { name: 'OISD small', url: 'https://small.oisd.nl/',
    note: 'Ads and trackers, tuned to almost never break anything.' },
  { name: 'OISD big', url: 'https://big.oisd.nl/',
    note: 'Ads, trackers and malware. Still very few false positives.' },
  { name: 'HaGeZi Light', url: 'https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/light.txt',
    note: 'Small and gentle.' },
  { name: 'HaGeZi Normal', url: 'https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/multi.txt',
    note: 'Ads, trackers, malware. A good default.' },
  { name: 'HaGeZi Pro', url: 'https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro.txt',
    note: 'Stricter; may block the odd site or app feature.' },
  { name: 'StevenBlack hosts', url: 'https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts',
    note: 'Classic unified hosts file.' },
];

let state = { status: null, lists: null, logKind: 'module', busy: false };

function duration(s) {
  if (!s) return '—';
  if (s < 3600) return `${Math.floor(s / 60)} min`;
  if (s < 172800) return `${Math.floor(s / 3600)} h`;
  return `${Math.floor(s / 86400)} days`;
}

// "1.2 of 24 MB": the DNS cache now, out of the most it may use.
function cacheSize(bytes, max) {
  if (!bytes) return '—';
  const mb = (b) => (b >= 10 * 1048576 ? String(Math.round(b / 1048576)) : (b / 1048576).toFixed(1));
  return max ? `${mb(bytes)} of ${Math.round(max / 1048576)} MB` : `${mb(bytes)} MB`;
}

function mem(kb) {
  if (!kb) return '—';
  return kb > 10240 ? `${Math.round(kb / 1024)} MB` : `${(kb / 1024).toFixed(1)} MB`;
}

// --- status -------------------------------------------------------------------

function renderStatus(s) {
  const dot = $('status-dot');
  const text = $('status-text');
  const btn = $('redirect-btn');
  $('module-version').textContent = s.module_version || '';

  if (!s.running) {
    dot.className = 'dot bad';
    if (s.redirect_active && s.redirect_enabled && s.network_fallback === false) {
      // Falling back is off: the redirect stays while Unbound is down.
      text.textContent = 'DNS blocked';
      $('status-sub').textContent = 'Unbound is not running, and falling back to the network\'s DNS is off, so lookups fail until it runs again.';
    } else {
      text.textContent = s.daemon ? 'Starting… / not running' : 'Not running';
      $('status-sub').textContent = 'Apps use the network\'s DNS while Unbound is down.';
    }
  } else if (s.starting && s.redirect_active && s.redirect_enabled && s.network_fallback === false) {
    // Falling back is off: the redirect is there before Unbound answers.
    dot.className = 'dot warn';
    text.textContent = 'Starting';
    $('status-sub').textContent = 'Unbound is starting. Falling back to the network\'s DNS is off, so lookups fail until it answers.';
  } else if (s.health_error && s.redirect_enabled) {
    // Still blocking through the network's DNS servers (amber), or not
    // blocking at all (red): held off, or DNS failing with falling back off.
    dot.className = s.network_dns ? 'dot warn' : 'dot bad';
    text.textContent = s.network_dns ? 'Network DNS fallback'
      : s.bypassed ? 'Not blocking' : 'Cannot resolve on this network';
    $('status-sub').textContent = s.health_error;
  } else if (s.redirect_active) {
    dot.className = 'dot ok';
    text.textContent = 'Protecting all DNS';
    $('status-sub').textContent = `Every app's DNS goes to Unbound on this phone. Resolver: ${s.resolver_label || 'Recursive'}.`;
  } else {
    dot.className = 'dot warn';
    text.textContent = 'Redirect off';
    $('status-sub').textContent = s.redirect_enabled
      ? 'Unbound is running; applying the redirect…'
      : 'Unbound is running, but apps use the network\'s DNS. Turn it back on after signing in to Wi-Fi.';
  }
  btn.disabled = false;
  $('cache-btn').disabled = !s.running;
  btn.textContent = s.redirect_enabled ? 'Turn off' : 'Turn on';
  btn.classList.toggle('primary', !s.redirect_enabled);

  const hit = s.queries ? Math.round((100 * s.cache_hits) / s.queries) : 0;
  // Blocked lookups are only counted while recording is on (Blocked
  // lookups page); the tile says so, and opens that page.
  const blockedTile = (st) => (st.blocked_recording
    ? el('a', { href: 'blocked.html', id: 'blocked-tile' },
      el('span', { id: 'blocked-tile-count' }, nf.format(st.blocked_lookups || 0)),
      el('span', { class: 'muted small block' }, `since ${sinceText(st.blocked_since)}`))
    : el('a', { href: 'blocked.html', id: 'blocked-tile', class: 'tile-action' }, 'Turn on recording'));
  const stats = $('stats');
  stats.replaceChildren(
    ...[
      ['Queries', nf.format(s.queries || 0)],
      ['Blocked', blockedTile(s)],
      ['From cache', s.queries ? `${hit}%` : '—'],
      ['DNS cache', s.running ? cacheSize(s.cache_bytes, s.cache_max_bytes) : '—'],
      ['Cached answers', s.running ? nf.format(s.cache_answers || 0) : '—'],
      ['Memory in use', mem(s.memory_kb)],
      ['Uptime', duration(s.uptime)],
      ['IPv6 DNS', !s.redirect_active ? '—'
        : ({ ok: 'Redirected', unsupported: 'Not redirected', blocked: 'Blocked' }[s.ipv6] || '—')],
      ['Unbound', s.version || '—'],
    ].map(([k, v]) => el('div', {}, el('dt', {}, k), el('dd', {}, v))),
  );

  $('stats-since').textContent = s.stats_since
    ? `Counted since ${new Date(s.stats_since * 1000).toLocaleDateString()} ·` : '';

  const w = [];
  if (s.error && !s.running) w.push(['bad', `Unbound failed to start: ${s.error}`]);
  if (s.running && s.private_dns && s.private_dns !== 'off' && s.private_dns !== 'null')
    w.push(['warn', 'Private DNS is on in Android settings, so DNS bypasses Unbound. Set it to Off.']);
  if (s.redirect_active && s.ipv6 === 'unsupported')
    w.push(['warn', 'This kernel cannot redirect IPv6 DNS, so IPv6 DNS servers are used directly.']);
  if (s.redirect_active && s.ipv6 === 'blocked')
    w.push(['warn', 'This kernel cannot redirect IPv6 DNS, and falling back to the network\'s DNS is off, so IPv6 DNS is blocked. Apps use IPv4 DNS servers; on an IPv6-only network, lookups fail.']);
  if (s.custom_refused)
    w.push(['warn', `Your custom.conf is not used: it sets ${s.custom_refused.split(' ').join(', ')}, which the module keeps to hold Unbound chrooted, unprivileged and on this phone only. Remove those lines in Settings → Advanced.`]);
  if (s.blocklist_error) w.push(['bad', s.blocklist_error]);
  if (s.blocked > 500000)
    w.push(['warn', `${nf.format(s.blocked)} blocked domains use a lot of memory (about ${Math.round(s.blocked * 0.4 / 1024)} MB). Consider fewer or smaller lists.`]);
  $('warnings').replaceChildren(...w.map(([k, m]) => el('p', { class: `notice ${k}` }, m)));

  $('blocked-total').textContent = `${nf.format(s.blocked || 0)} domains`;
  const refresh = $('refresh');
  if (document.activeElement !== refresh) refresh.value = String(s.refresh_hours || 24);

  const us = $('update-status');
  const upd = $('update-btn');
  if (s.updating) {
    us.textContent = 'Updating blocklists…';
    upd.disabled = true;
  } else {
    upd.disabled = false;
    us.textContent = s.last_update
      ? `Last update ${ago(s.last_update)}${s.last_update_ok ? '' : ' (some lists failed)'}`
      : '';
  }
}

// One status read at a time: a slow one (a big blocklist loading) is not
// joined by the next poll's. A refresh asked for meanwhile reads again once
// it ends.
let statusRead = null;
let statusAgain = false;
function refreshStatus() {
  if (statusRead) { statusAgain = true; return statusRead; }
  statusRead = (async () => {
    do { statusAgain = false; await readStatus(); } while (statusAgain);
  })().finally(() => { statusRead = null; });
  return statusRead;
}

// netKey: the status fields the Network card's line also shows.
const netKey = (s) => [s.running, s.redirect_enabled, s.redirect_active, s.bypassed,
  s.network_dns, s.health_error, s.resolver, s.private_dns].join('|');

async function readStatus() {
  try {
    const s = await ctlJson('status');
    const prev = state.status;
    state.status = s;
    renderStatus(s);
    // A list update finished. Compare the finish time, not just the
    // "updating" flag: a quick update can start and end between two polls.
    if (prev && !s.updating && (prev.updating || prev.last_update !== s.last_update)) refreshLists();
    // What the Network card's line depends on changed (Unbound started or
    // stopped, the redirect, a fallback): read it now, not at its next poll.
    if (prev && netKey(prev) !== netKey(s)) refreshNetwork();
  } catch (e) {
    $('status-dot').className = 'dot bad';
    $('status-text').textContent = 'Cannot reach the module';
    $('status-sub').textContent = e.message;
  }
}

// --- the Network card ---------------------------------------------------------
// Collapsed, one line (ctl.sh network's summary); open, the details. The
// open state is remembered.

const NET_OPEN_KEY = 'unbound.netOpen';
const TLS_WORDS = {
  ok: 'works', cut: 'cut off during the handshake', port: 'no connection', cert: 'certificate not valid',
};

function clockTime(ts) {
  return new Date(ts * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
}

function li(level, text) {
  const e = document.createElement('li');
  const d = document.createElement('span');
  d.className = `dot ${level}`;
  d.setAttribute('aria-hidden', 'true');
  e.append(d, document.createTextNode(text));
  return e;
}

function renderNetwork(n) {
  $('net-dot').className = `dot ${n.summary.level}`;
  $('net-line').textContent = n.summary.text;

  const kv = $('net-kv');
  kv.textContent = '';
  const row = (k, v) => {
    const dt = document.createElement('dt'); dt.textContent = k;
    const dd = document.createElement('dd'); dd.textContent = v;
    kv.append(dt, dd);
  };
  const net = n.network;
  row('Connected to', net.dns ? `${net.type} · its DNS ${net.dns.split(' ').join(', ')}` : net.type);
  const u = n.upstream;
  const asks = {
    own: u.want === 'Recursive' ? 'the internet\'s DNS servers itself (Recursive)' : u.want,
    network: `the network's DNS${u.network_dns ? ` (${u.network_dns.split(' ').join(', ')})` : ''}${u.since ? `, since ${clockTime(u.since)}` : ''}`,
    held: `nothing: apps use the network's DNS without blocking${u.since ? `, since ${clockTime(u.since)}` : ''}`,
    off: 'nothing: the redirect is off',
    down: (state.status && state.status.redirect_active && state.status.network_fallback === false)
      ? 'nothing: DNS is blocked until Unbound runs' : 'nothing: Unbound is not running',
  }[u.now] || u.now;
  row('Unbound asks', asks);
  if (u.now !== 'own') row('Settings ask for', u.want);
  if (n.local_names) row('Local names', n.local_names);

  const notes = $('net-notes');
  notes.textContent = '';
  const note = (cls, text) => {
    const p = document.createElement('p'); p.className = cls ? `notice ${cls}` : 'muted small'; p.textContent = text; notes.append(p);
  };
  if (net.captive) note('warn', 'This network wants you to sign in (a captive portal). DNS may fail until you do.');
  if (n.private_dns && !['off', 'null', ''].includes(n.private_dns)) note('warn', 'Private DNS is on in Android\'s settings. Apps\' DNS goes around Unbound, so nothing is blocked.');
  if (n.spoof_last && Date.now() / 1000 - n.spoof_last < 86400) {
    note('warn', `At ${clockTime(n.spoof_last)}, Unbound got a flood of forged replies, a sign that someone tried to poison its cache. It emptied the cache (and the saved copy) to be safe. If this keeps happening on one network, avoid it or use an encrypted resolver.`);
  }
  if (net.vpn) note('', 'A VPN is on. Apps whose traffic goes through it may use the VPN\'s DNS instead of Unbound.');
  if (net.nat64) note('', 'IPv6-only network: IPv4 reaches the internet through NAT64.');

  // The encrypted DNS check: shown with an encrypted resolver, or a check of one.
  const c = n.check;
  const show = u.want !== 'Recursive' || (c && c.resolver !== 'recursive');
  $('net-check').hidden = !show;
  const list = $('net-checks');
  list.textContent = '';
  if (c && show) {
    for (const sv of c.servers) {
      const who = `${sv.addr} (${sv.name})`;
      list.append(li(sv.named === 'port' && sv.bare !== 'ok' ? 'bad' : 'ok', `Port ${sv.port} on ${who}: ${sv.named === 'port' && sv.bare !== 'ok' ? 'no connection' : 'reachable'}`));
      list.append(li(sv.named === 'ok' ? 'ok' : 'bad', `With the server's name: ${TLS_WORDS[sv.named] || sv.named}`));
      if (sv.bare !== '-') list.append(li(sv.bare === 'ok' ? 'ok' : 'bad', `Without the name: ${TLS_WORDS[sv.bare] || sv.bare}`));
    }
    if (c.clock === null) list.append(li('', 'Phone clock: could not be checked'));
    else if (Math.abs(c.clock) <= 300) list.append(li('ok', 'Phone clock: right'));
    else list.append(li('bad', `Phone clock: ${Math.round(Math.abs(c.clock) / 60)} min ${c.clock > 0 ? 'ahead' : 'behind'}`));
  }
  $('net-verdict').textContent = c ? c.text : 'Not checked yet on this network.';
  $('net-check-when').textContent = n.check_running ? 'Checking…'
    : (c ? `Checked ${ago(c.time)}${n.check_current ? '' : ', on an earlier network'}` : '');
  $('net-check-btn').disabled = n.check_running;
  $('net-fix').hidden = !(c && n.check_current && c.verdict === 'sni' && !n.hide_sni);

  const ev = $('net-events');
  ev.textContent = '';
  for (const e of n.events) {
    const item = document.createElement('li');
    item.textContent = `${e.time.slice(11, 16)} · ${e.text}`;
    item.title = e.time;
    ev.append(item);
  }
  if (!n.events.length) ev.append(Object.assign(document.createElement('li'), { textContent: 'Nothing yet.' }));
}

let netRead = null;
function refreshNetwork() {
  if (netRead) return netRead;
  netRead = ctlJson('network').then(renderNetwork).catch((e) => {
    $('net-dot').className = 'dot bad';
    $('net-line').textContent = `Network: ${e.message}`;
  }).finally(() => { netRead = null; });
  return netRead;
}

async function netCheck() {
  $('net-check-when').textContent = 'Checking…';
  $('net-check-btn').disabled = true;
  try {
    await ctl('netcheck');
  } catch (e) {
    toast(e.message, true);
  }
  await refreshNetwork();
}

// --- lists --------------------------------------------------------------------

function sourceItem(src) {
  const sw = el('input', { type: 'checkbox', 'aria-label': `Enable ${src.name}` });
  sw.checked = !!src.enabled;
  sw.addEventListener('change', () => act(
    () => ctl('list-enable', src.id, sw.checked ? '1' : '0'),
    sw.checked ? `${src.name} enabled` : `${src.name} disabled`,
  ));
  let sub;
  if (src.status === 'error') {
    sub = el('div', { class: 'item-sub bad' }, `Update failed: ${src.message || 'unknown error'}`
      + (src.count ? ` · using last copy (${nf.format(src.count)})` : ''));
  } else if (src.updated) {
    sub = el('div', { class: 'item-sub' }, `${nf.format(src.count)} domains · updated ${ago(src.updated)}`);
  } else {
    sub = el('div', { class: 'item-sub' }, 'Not downloaded yet');
  }
  return el('li', {},
    el('label', { class: 'switch' }, sw, el('span')),
    el('div', { class: 'item-main' },
      el('div', { class: 'item-title' }, src.name),
      sub,
      el('div', { class: 'item-sub' }, src.url)),
    confirmButton(`Remove ${src.name}`, () => act(() => ctl('list-remove', src.id), `${src.name} removed`)));
}

function renderLists(l) {
  const items = [
    ...l.sources.map(sourceItem),
    ...l.local.map((f) => el('li', {},
      el('div', { class: 'item-main' },
        el('div', { class: 'item-title' }, f.file),
        el('div', { class: 'item-sub' }, `${nf.format(f.count)} domains · local file in ${l.local_dir}`)))),
  ];
  $('sources').replaceChildren(...items);
  $('sources-empty').hidden = items.length > 0;

  $('allow').replaceChildren(...l.allow.map((d) => el('li', {},
    el('div', { class: 'item-main' }, el('div', { class: 'item-title' }, d)),
    el('button', {
      type: 'button', class: 'icon-btn', 'aria-label': `Remove ${d} from allowlist`, title: 'Remove',
      onclick: () => act(() => ctl('allow-remove', d), `${d} removed from allowlist`),
    }, icon('close')))));

  $('own').replaceChildren(...(l.block || []).map((d) => el('li', {},
    el('div', { class: 'item-main' }, el('div', { class: 'item-title' }, d)),
    el('button', {
      type: 'button', class: 'icon-btn', 'aria-label': `Remove ${d} from my blocklist`, title: 'Remove',
      onclick: () => act(() => ctl('block-remove', d), `${d} is no longer blocked by you`),
    }, icon('close')))));

  const have = new Set(l.sources.map((s) => s.url));
  const sel = $('preset');
  const keep = sel.value;
  sel.replaceChildren(
    ...PRESETS.filter((p) => !have.has(p.url)).map((p) => el('option', { value: p.url }, p.name)),
    el('option', { value: 'custom' }, 'Custom URL…'),
  );
  if ([...sel.options].some((o) => o.value === keep)) sel.value = keep;
  onPresetChange();
}

async function refreshLists() {
  try {
    state.lists = await ctlJson('lists');
    renderLists(state.lists);
  } catch (e) {
    toast(e.message, true);
  }
}

// Run an action, then refresh everything. One at a time.
async function act(fn, okMsg) {
  if (state.busy) return;
  state.busy = true;
  document.body.classList.add('busy');
  try {
    await fn();
    if (okMsg) toast(okMsg);
  } catch (e) {
    toast(e.message, true);
  } finally {
    state.busy = false;
    document.body.classList.remove('busy');
    await Promise.all([refreshLists(), refreshStatus(), refreshNetwork()]);
  }
}

function onPresetChange() {
  const v = $('preset').value;
  const custom = v === 'custom';
  $('custom-fields').hidden = !custom;
  const p = PRESETS.find((x) => x.url === v);
  $('preset-note').textContent = p ? p.note : (custom ? 'Any https list in hosts, domain, adblock or dnsmasq format.' : '');
}

async function addList(ev) {
  ev.preventDefault();
  const v = $('preset').value;
  let url;
  let name;
  if (v === 'custom') {
    url = $('custom-url').value.trim();
    name = $('custom-name').value.trim();
    if (!/^https:\/\//i.test(url)) { toast('Only https:// lists are supported.', true); return; }
  } else {
    const p = PRESETS.find((x) => x.url === v);
    if (!p) return;
    url = p.url;
    name = p.name;
  }
  await act(async () => {
    const args = ['list-add', url];
    if (name) args.push(name);
    await ctl(...args);
    await ctl('update-lists', '--bg');
    $('custom-url').value = '';
    $('custom-name').value = '';
  }, `Added ${name || url}; downloading…`);
}

async function addOwnBlock(ev) {
  ev.preventDefault();
  const input = $('own-input');
  const d = input.value.trim().replace(/^https?:\/\//i, '').replace(/\/.*$/, '');
  if (!d) return;
  await act(async () => {
    await ctl('block-add', d);
    input.value = '';
  }, `${d.replace(/^\*\./, '')} and its subdomains are blocked`);
}

async function addAllow(ev) {
  ev.preventDefault();
  const input = $('allow-input');
  const d = input.value.trim().replace(/^https?:\/\//i, '').replace(/\/.*$/, '');
  if (!d) return;
  await act(async () => {
    await ctl('allow-add', d);
    input.value = '';
  }, `${d} will not be blocked`);
}

// --- log ------------------------------------------------------------------------

async function refreshLog() {
  try {
    const out = state.logKind === 'diag' ? await ctl('diag') : await ctl('log', state.logKind, '300');
    const pre = $('log');
    pre.textContent = out || '(empty)';
    pre.scrollTop = pre.scrollHeight;
  } catch (e) {
    $('log').textContent = e.message;
  }
}

// --- wiring -----------------------------------------------------------------------

function init() {
  $('redirect-btn').addEventListener('click', () => {
    const on = !(state.status && state.status.redirect_enabled);
    act(() => ctl('redirect', on ? 'on' : 'off'), on ? 'Redirect on' : 'Redirect off: apps use the network\'s DNS');
  });
  $('preset').addEventListener('change', onPresetChange);
  $('add-form').addEventListener('submit', addList);
  $('allow-form').addEventListener('submit', addAllow);
  $('own-form').addEventListener('submit', addOwnBlock);
  $('stats-reset-slot').replaceWith(confirmButton('Reset statistics',
    () => act(() => ctl('stats-reset'), 'Statistics reset'),
    { class: 'link-btn', text: 'Reset', armedText: 'Tap again to reset' }));
  $('update-btn').addEventListener('click', () => act(() => ctl('update-lists', '--force', '--bg'), 'Updating all lists…'));
  $('cache-btn').addEventListener('click', () => act(() => ctl('cache-clear'), 'DNS cache cleared'));
  $('refresh').addEventListener('change', (e) => act(() => ctl('set', 'refresh_hours', e.target.value), 'Refresh interval saved'));
  $('log-details').addEventListener('toggle', (e) => { if (e.target.open) refreshLog(); });
  $('log-refresh').addEventListener('click', refreshLog);
  $('log-copy').addEventListener('click', async () => {
    const text = $('log').textContent;
    try {
      await navigator.clipboard.writeText(text);
      toast('Copied');
    } catch {
      // Older WebViews: select the text so it can be copied by hand.
      const r = document.createRange();
      r.selectNodeContents($('log'));
      const sel = window.getSelection();
      sel.removeAllRanges();
      sel.addRange(r);
      toast('Selected; long-press to copy');
    }
  });
  for (const b of document.querySelectorAll('[data-log]')) {
    b.addEventListener('click', () => {
      state.logKind = b.dataset.log;
      for (const o of document.querySelectorAll('[data-log]')) {
        o.classList.toggle('active', o === b);
        o.setAttribute('aria-selected', String(o === b));
      }
      refreshLog();
    });
  }

  const nd = $('net-details');
  nd.open = localStorage.getItem(NET_OPEN_KEY) === '1';
  nd.addEventListener('toggle', () => {
    localStorage.setItem(NET_OPEN_KEY, nd.open ? '1' : '0');
    if (nd.open) refreshNetwork();
  });
  $('net-check-btn').addEventListener('click', netCheck);
  $('net-fix-btn').addEventListener('click', () => act(async () => {
    const r = await ctlResult('settings-apply', 'HIDE_SNI=1');
    if (!r.ok) throw new Error(r.error || 'Not applied');
    await netCheck();
  }, 'Hide server name is on'));

  refreshStatus();
  refreshLists();
  refreshNetwork();
  setInterval(() => { if (!document.hidden && !state.busy && !statusRead) refreshStatus(); }, 3000);
  setInterval(() => { if (!document.hidden && !state.busy) refreshNetwork(); }, 15000);
  document.addEventListener('visibilitychange', () => { if (!document.hidden) refreshStatus(); });
}

init();
