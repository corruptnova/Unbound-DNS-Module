'use strict';

// allowState(NAME, ALLOW, BLOCK): why NAME is not blocked, as merge.awk
// decides it: the closest entry does, and at the same name "Never block"
// comes before "Always block". 'own': it stands in ALLOW itself; 'parent': a
// domain above it does; '': neither.
function allowState(name, allow, block) {
  let domain = name.toLowerCase();
  const never = new Set(allow);
  const always = new Set(block);
  if (never.has(domain)) return 'own';
  while (domain) {
    if (never.has(domain)) return 'parent';
    if (always.has(domain)) return '';
    domain = domain.includes('.') ? domain.slice(domain.indexOf('.') + 1) : '';
  }
  return '';
}

// Activity: what was blocked, the numbers, the logs.
(() => {
  // --- blocked ----------------------------------------------------------------------

  let drawn = ''; // what the rows show now: they stay as they are until it changes

  function allowButton(name) {
    const lists = live.lists.value;
    if (!lists) return null;
    const state = allowState(name, lists.allow, lists.block || []);
    if (state === 'parent') return el('span', { class: 'muted small' }, 'Allowed');
    const isOwn = state === 'own';
    const button = el('button', { type: 'button', class: 'btn text', 'aria-pressed': String(isOwn), 'aria-label': `Allow ${name}` },
      isOwn ? 'Allowed' : 'Allow');
    button.addEventListener('click', () => {
      button.disabled = true;
      act(() => ctl(isOwn ? 'allow-remove' : 'allow-add', name),
        isOwn ? `${name} can be blocked again` : `${name} will not be blocked`)
        // Refused: the lists are as they were, so the row would not be drawn anew.
        .then((ok) => { if (!ok) button.disabled = false; });
    });
    return button;
  }

  function blockedRow(blocked) {
    const details = [blocked.last, `×${numbers.format(blocked.count)}`];
    if (blocked.zone && blocked.zone !== blocked.name) details.push(`caught by ${blocked.zone}`);
    return el('li', {}, el('div', { class: 'item-main' },
      el('div', { class: 'item-title' }, blocked.name),
      el('div', { class: 'item-sub' }, details.join(' · '))), allowButton(blocked.name));
  }

  function render() {
    const blocked = live.blocked.value;
    if (!blocked) return;
    loadedNow('activity');
    if (!acting) $('blocked-switch').checked = !!blocked.on;
    const lists = live.lists.value;
    const toDraw = JSON.stringify([blocked.names, lists && lists.allow, lists && lists.block]);
    if (toDraw !== drawn) {
      drawn = toDraw;
      $('blocked-list').replaceChildren(...blocked.names.map(blockedRow));
    }
    $('blocked-head').hidden = blocked.names.length === 0 && !blocked.total;
    $('blocked-summary').textContent = `${numbers.format(blocked.total)} blocked since ${sinceText(blocked.since)}`;
    $('blocked-empty').hidden = blocked.names.length > 0;
    $('blocked-empty').textContent = blocked.on ? 'Nothing blocked yet.' : 'Recording is off.';
  }
  live.blocked.draw(render).fail((error) => toast(error.message, true));
  live.lists.draw(render);

  $('blocked-switch').addEventListener('change', (event) => {
    const value = event.target.checked ? 1 : 0;
    act(() => setNow('LOG_BLOCKED', value));
  });
  $('blocked-clear-slot').replaceWith(confirmButton('Clear', () => act(() => ctl('blocked-clear'), 'Cleared'),
    { class: 'btn text', text: 'Clear', armedText: 'Tap again to clear' }));

  // --- numbers -----------------------------------------------------------------------

  function duration(seconds) {
    if (!seconds) return '—';
    if (seconds < 3600) return `${Math.floor(seconds / 60)} min`;
    if (seconds < 172800) return `${Math.floor(seconds / 3600)} h`;
    return `${Math.floor(seconds / 86400)} days`;
  }

  // "1.2 of 24 MB": the DNS cache now, out of the most it may use.
  function cacheSize(bytes, max) {
    if (!bytes) return '—';
    const megabytes = (size) => (size >= 10 * 1048576 ? String(Math.round(size / 1048576)) : (size / 1048576).toFixed(1));
    return max ? `${megabytes(bytes)} of ${Math.round(max / 1048576)} MB` : `${megabytes(bytes)} MB`;
  }

  function memorySize(kb) {
    if (!kb) return '—';
    return kb > 10240 ? `${Math.round(kb / 1024)} MB` : `${(kb / 1024).toFixed(1)} MB`;
  }

  // Blocked lookups are only counted while recording is on; the tile says so,
  // and opens where it is turned on.
  function blockedTile(status) {
    if (!status.blocked_recording) return el('a', { href: '#activity', id: 'blocked-tile', class: 'tile-action' }, 'Turn on recording');
    return el('a', { href: '#activity', id: 'blocked-tile' },
      el('span', { id: 'blocked-tile-count' }, numbers.format(status.blocked_lookups || 0)),
      el('span', { class: 'muted small block' }, `since ${sinceText(status.blocked_since)}`));
  }

  live.status.draw((status) => {
    $('cache-btn').disabled = !status.running;
    $('stats').replaceChildren(...[
      ['Queries', numbers.format(status.queries || 0)],
      ['Blocked', blockedTile(status)],
      ['From cache', status.queries ? `${Math.round((100 * status.cache_hits) / status.queries)}%` : '—'],
      ['DNS cache', status.running ? cacheSize(status.cache_bytes, status.cache_max_bytes) : '—'],
      ['Cached answers', status.running ? numbers.format(status.cache_answers || 0) : '—'],
      ['Memory in use', memorySize(status.memory_kb)],
      ['Uptime', duration(status.uptime)],
      ['IPv6 DNS', !status.redirect_active ? '—'
        : ({ ok: 'Redirected', unsupported: 'Not redirected', blocked: 'Blocked' }[status.ipv6] || '—')],
    ].map(([label, value]) => el('div', {}, el('dt', {}, label), el('dd', {}, value))));
    $('stats-since').textContent = status.stats_since
      ? `Counted since ${new Date(status.stats_since * 1000).toLocaleDateString()} ·` : '';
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
    } catch (error) {
      text = error.message;
    }
    if (asked !== kind) return; // another one was chosen meanwhile
    const logText = $('log');
    logText.textContent = text;
    logText.scrollTop = logText.scrollHeight;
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
  for (const button of kinds) {
    button.addEventListener('click', () => {
      kind = button.dataset.log;
      for (const other of kinds) other.setAttribute('aria-selected', String(other === button));
      refreshLog();
    });
  }
})();
