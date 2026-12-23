'use strict';

// allowState(NAME, ALLOW, BLOCK): why NAME is not blocked, as merge.awk
// decides it: the closest entry does, and at the same name "Never block"
// comes before "Always block". 'own': it stands in ALLOW itself; 'parent': a
// domain above it does; '': neither.
function allowState(name, allow, block) {
  let d = name.toLowerCase();
  const never = new Set(allow);
  const always = new Set(block);
  if (never.has(d)) return 'own';
  while (d) {
    if (never.has(d)) return 'parent';
    if (always.has(d)) return '';
    d = d.includes('.') ? d.slice(d.indexOf('.') + 1) : '';
  }
  return '';
}

// Activity: what was blocked, the numbers, the logs.
(() => {
  // --- blocked ----------------------------------------------------------------------

  let drawn = ''; // what the rows show now: they stay as they are until it changes

  function allowButton(name) {
    const l = live.lists.value;
    if (!l) return null;
    const is = allowState(name, l.allow, l.block || []);
    if (is === 'parent') return el('span', { class: 'muted small' }, 'Allowed');
    const own = is === 'own';
    const b = el('button', { type: 'button', class: 'btn text', 'aria-pressed': String(own), 'aria-label': `Allow ${name}` },
      own ? 'Allowed' : 'Allow');
    b.addEventListener('click', () => {
      b.disabled = true;
      act(() => ctl(own ? 'allow-remove' : 'allow-add', name),
        own ? `${name} can be blocked again` : `${name} will not be blocked`)
        // Refused: the lists are as they were, so the row would not be drawn anew.
        .then((ok) => { if (!ok) b.disabled = false; });
    });
    return b;
  }

  function row(n) {
    const sub = [n.last, `×${nf.format(n.count)}`];
    if (n.zone && n.zone !== n.name) sub.push(`caught by ${n.zone}`);
    return el('li', {}, el('div', { class: 'item-main' },
      el('div', { class: 'item-title' }, n.name),
      el('div', { class: 'item-sub' }, sub.join(' · '))), allowButton(n.name));
  }

  function render() {
    const b = live.blocked.value;
    if (!b) return;
    loadedNow('activity');
    if (!acting) $('blocked-switch').checked = !!b.on;
    const l = live.lists.value;
    const now = JSON.stringify([b.names, l && l.allow, l && l.block]);
    if (now !== drawn) {
      drawn = now;
      $('blocked-list').replaceChildren(...b.names.map(row));
    }
    $('blocked-head').hidden = b.names.length === 0 && !b.total;
    $('blocked-summary').textContent = `${nf.format(b.total)} blocked since ${sinceText(b.since)}`;
    $('blocked-empty').hidden = b.names.length > 0;
    $('blocked-empty').textContent = b.on ? 'Nothing blocked yet.' : 'Recording is off.';
  }
  live.blocked.draw(render).fail((e) => toast(e.message, true));
  live.lists.draw(render);

  $('blocked-switch').addEventListener('change', (ev) => {
    const v = ev.target.checked ? 1 : 0;
    act(() => setNow('LOG_BLOCKED', v));
  });
  $('blocked-clear-slot').replaceWith(confirmButton('Clear', () => act(() => ctl('blocked-clear'), 'Cleared'),
    { class: 'btn text', text: 'Clear', armedText: 'Tap again to clear' }));

  // --- numbers -----------------------------------------------------------------------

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

  // Blocked lookups are only counted while recording is on; the tile says so,
  // and opens where it is turned on.
  function blockedTile(s) {
    if (!s.blocked_recording) return el('a', { href: '#activity', id: 'blocked-tile', class: 'tile-action' }, 'Turn on recording');
    return el('a', { href: '#activity', id: 'blocked-tile' },
      el('span', { id: 'blocked-tile-count' }, nf.format(s.blocked_lookups || 0)),
      el('span', { class: 'muted small block' }, `since ${sinceText(s.blocked_since)}`));
  }

  live.status.draw((s) => {
    $('cache-btn').disabled = !s.running;
    $('stats').replaceChildren(...[
      ['Queries', nf.format(s.queries || 0)],
      ['Blocked', blockedTile(s)],
      ['From cache', s.queries ? `${Math.round((100 * s.cache_hits) / s.queries)}%` : '—'],
      ['DNS cache', s.running ? cacheSize(s.cache_bytes, s.cache_max_bytes) : '—'],
      ['Cached answers', s.running ? nf.format(s.cache_answers || 0) : '—'],
      ['Memory in use', mem(s.memory_kb)],
      ['Uptime', duration(s.uptime)],
      ['IPv6 DNS', !s.redirect_active ? '—'
        : ({ ok: 'Redirected', unsupported: 'Not redirected', blocked: 'Blocked' }[s.ipv6] || '—')],
    ].map(([k, v]) => el('div', {}, el('dt', {}, k), el('dd', {}, v))));
    $('stats-since').textContent = s.stats_since
      ? `Counted since ${new Date(s.stats_since * 1000).toLocaleDateString()} ·` : '';
  }).fail(() => { $('cache-btn').disabled = true; });

  $('stats-reset-slot').replaceWith(confirmButton('Reset statistics',
    () => act(() => ctl('stats-reset'), 'Statistics reset'),
    { class: 'link-btn', text: 'Reset', armedText: 'Tap again to reset' }));
  $('cache-btn').addEventListener('click', () => act(() => ctl('cache-clear'), 'DNS cache cleared'));

  // --- logs ---------------------------------------------------------------------------

  let kind = 'module';

  async function refreshLog() {
    const asked = kind;
    let text;
    try {
      text = (asked === 'diag' ? await ctl('diag') : await ctl('log', asked, '300')) || '(empty)';
    } catch (e) {
      text = e.message;
    }
    if (asked !== kind) return; // another one was chosen meanwhile
    const pre = $('log');
    pre.textContent = text;
    pre.scrollTop = pre.scrollHeight;
  }

  Nav.onShow((page) => { if (page === 'activity/log') refreshLog(); });
  $('log-refresh').addEventListener('click', refreshLog);
  $('log-copy').addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText($('log').textContent);
      toast('Copied');
    } catch {
      // Older WebViews: select the text so it can be copied by hand.
      getSelection().selectAllChildren($('log'));
      toast('Selected; long-press to copy');
    }
  });
  const kinds = [...document.querySelectorAll('[data-log]')];
  for (const b of kinds) {
    b.addEventListener('click', () => {
      kind = b.dataset.log;
      for (const o of kinds) o.setAttribute('aria-selected', String(o === b));
      refreshLog();
    });
  }
})();
