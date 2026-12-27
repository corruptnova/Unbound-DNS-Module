'use strict';

// Settings: one form over all its pages, applied together. What is chosen
// and not applied yet stays as it is when the settings are read anew.
const Settings = (() => {
  const KEYS = ['RESOLVER', 'CACHE_SIZE', 'CACHE_MIN_TTL', 'CACHE_MAX_TTL', 'PREFETCH', 'SERVE_EXPIRED',
    'CACHE_KEEP', 'THREADS', 'DNSSEC', 'DNSSEC_PERMISSIVE', 'QNAME_MIN', 'REBIND_PROTECT', 'REBIND_ALLOW', 'UPSTREAM_IPV6',
    'LOCAL_NAMES', 'LOG_LEVEL', 'NETWORK_FALLBACK', 'NOTIFY', 'HIDE_SNI'];
  // Settings only the supervisor reads apply without restarting Unbound.
  const NO_RESTART = ['NOTIFY', 'CACHE_KEEP', 'LOCAL_NAMES', 'NETWORK_FALLBACK'];

  const form = $('settings-form');
  const field = (k) => form.elements[k];

  // One domain per line <-> ctl.sh's "a,b", in the form it keeps them.
  const domains = (text) => [...new Set(text.toLowerCase().split(/[\s,]+/)
    .map((d) => d.replace(/^\*\./, '').replace(/\.$/, '')).filter(Boolean))].join(',');
  const domainLines = (list) => list.replaceAll(',', '\n');

  function get(k) {
    const f = field(k);
    if (k === 'REBIND_ALLOW') return domains(f.value);
    if (f instanceof RadioNodeList) return f.value;
    return f.type === 'checkbox' ? (f.checked ? '1' : '0') : String(f.value).trim();
  }
  function put(k, v) {
    const f = field(k);
    // As it is typed (an empty line, say) unless it says something else.
    if (k === 'REBIND_ALLOW') { if (get(k) !== v) f.value = domainLines(v); }
    else if (f instanceof RadioNodeList || f.type !== 'checkbox') f.value = v;
    else f.checked = v === '1';
  }

  // --- your servers: a row each, or as text -------------------------------------------

  let rows = [];        // {addr, name}
  let openRow = null;   // the one being edited
  let asText = false;

  // "address tls-name" lines <-> ctl.sh's "address#tls-name" items.
  const fromText = (text) => text.split('\n').map((l) => l.trim()).filter(Boolean).map((l) => {
    if (l.includes('#')) return l.replace(/\s+/g, '');
    const [addr, name] = l.split(/\s+/);
    return name ? `${addr}#${name}` : addr;
  });
  const servers = () => (asText ? fromText($('forwarders').value)
    : rows.filter((r) => r.addr || r.name).map((r) => (r.name ? `${r.addr}#${r.name}` : r.addr)));

  function setServers(list) {
    rows = list.map((f) => { const [addr, name = ''] = f.split('#'); return { addr, name }; });
    openRow = null;
    $('forwarders').value = list.map((f) => f.replace('#', ' ')).join('\n');
    drawServers();
  }

  function serverItem(r) {
    const title = el('span', { class: 'item-title block' });
    const sub = el('span', { class: 'item-sub block' });
    const head = el('button', { type: 'button', class: 'item-main item-open', 'aria-expanded': String(r === openRow) }, title, sub);
    const texts = () => {
      title.textContent = r.addr || 'New server';
      sub.textContent = r.name || 'No name yet';
    };
    texts();
    head.addEventListener('click', () => { openRow = r === openRow ? null : r; drawServers(); });
    const li = el('li', { class: 'wrap' }, head);
    if (r !== openRow) return li;
    const input = (key, label, hint) => {
      const i = el('input', { type: 'text', inputmode: 'url', placeholder: hint, 'aria-label': label, autocapitalize: 'off', spellcheck: 'false' });
      i.value = r[key];
      i.addEventListener('input', () => { r[key] = i.value.trim(); texts(); });
      return el('label', { class: 'field' }, label, i);
    };
    li.append(el('div', { class: 'item-more' },
      input('addr', 'Address, port optional (address@853)', '9.9.9.9'),
      input('name', 'TLS name', 'dns.quad9.net'),
      el('button', {
        type: 'button', class: 'btn', onclick: () => {
          rows = rows.filter((x) => x !== r);
          openRow = null;
          drawServers();
          refreshUi();
        },
      }, 'Remove')));
    return li;
  }

  function drawServers() {
    // One left empty goes once it is closed.
    rows = rows.filter((r) => r === openRow || r.addr || r.name);
    $('servers-text').hidden = !asText;
    $('servers-list').hidden = asText;
    $('servers-mode').textContent = asText ? 'Edit as list' : 'Edit as text';
    $('servers').replaceChildren(...rows.map(serverItem));
  }

  $('server-add').addEventListener('click', () => {
    openRow = { addr: '', name: '' };
    rows.push(openRow);
    drawServers();
    $('servers').querySelector('input').focus();
  });
  $('servers-mode').addEventListener('click', () => {
    const list = servers();
    asText = !asText;
    setServers(list);
  });

  // --- what is changed ----------------------------------------------------------------

  function changes() {
    const v = live.settings.value;
    if (!v) return [];
    const out = KEYS.filter((k) => get(k) !== v.settings[k]).map((k) => `${k}=${get(k)}`);
    const list = servers().join(',');
    if (get('RESOLVER') === 'custom' && list !== v.forwarders.join(',')) out.push(`FORWARDERS=${list}`);
    return out;
  }

  function refreshUi() {
    const n = changes().length;
    $('tab-settings').classList.toggle('dirty', n > 0);
    const bar = n > 0 && Nav.page !== null && Nav.tab === 'settings';
    $('apply-bar').hidden = !bar;
    document.body.classList.toggle('unsaved', bar);
    $('apply-summary').textContent = count(n, 'unsaved change');
    $('custom-servers').hidden = get('RESOLVER') !== 'custom';
    field('DNSSEC_PERMISSIVE').disabled = get('DNSSEC') !== '1';
    field('HIDE_SNI').disabled = get('RESOLVER') === 'recursive';
    $('dnssec-off-warning').hidden = get('DNSSEC') === '1';
    $('rebind-allow').hidden = get('REBIND_PROTECT') !== '1';
  }

  function renderAnchor(a) {
    const keys = (a.keys || []).map((k) => `${k.id}${k.state ? ` (${k.state.toLowerCase()})` : ''}`);
    const when = a.last_success ? `last confirmed ${ago(a.last_success)}`
      : (a.modified ? `file changed ${ago(a.modified)}` : 'not checked yet');
    $('anchor-status').textContent = keys.length
      ? `Root keys ${keys.join(', ')} · ${when}`
      : 'No root key found. Use "Reset to built-in".';
  }

  // What each page of the list is set to now.
  function lines(s, forwarders) {
    const on = (k) => (s[k] === '1' ? 'on' : 'off');
    const resolver = { recursive: 'Recursive', cloudflare: 'Cloudflare', quad9: 'Quad9', controld: 'ControlD free',
      custom: `Custom · ${count(forwarders.length, 'server')}` }[s.RESOLVER] || s.RESOLVER;
    $('line-dns').textContent = resolver + (s.RESOLVER !== 'recursive' && s.HIDE_SNI === '1' ? ' · server name hidden' : '');
    $('line-privacy').textContent = `DNSSEC ${s.DNSSEC === '1' && s.DNSSEC_PERMISSIVE === '1' ? 'only logs failures' : on('DNSSEC')} · rebinding protection ${on('REBIND_PROTECT')}`;
    if (s.REBIND_PROTECT === '1' && s.REBIND_ALLOW) $('line-privacy').textContent += `, ${count(s.REBIND_ALLOW.split(',').length, 'exception')}`;
    $('line-networks').textContent = `IPv6 ${on('UPSTREAM_IPV6')} · local names ${on('LOCAL_NAMES')} · fallback ${on('NETWORK_FALLBACK')}`;
    $('line-cache').textContent = `${{ small: 'Small', medium: 'Medium', large: 'Large' }[s.CACHE_SIZE] || s.CACHE_SIZE} cache${s.CACHE_KEEP === '1' ? ', kept across restarts' : ''}`;
  }

  function showError(msg) {
    const e = $('apply-error');
    e.textContent = msg;
    e.hidden = false;
    scrollTo({ top: 0, behavior: 'smooth' });
  }

  // --- read, apply ----------------------------------------------------------------------

  let whole = false; // the next read replaces what is not applied yet, too

  function fill(v, before) {
    for (const k of KEYS) if (!before || get(k) === before.settings[k]) put(k, v.settings[k]);
    const list = v.forwarders.join(',');
    const was = servers().join(',');
    if (!before || (was === before.forwarders.join(',') && was !== list)) setServers(v.forwarders);
  }

  live.settings.draw((v, before) => {
    form.classList.remove('loading');
    fill(v, whole ? null : before);
    whole = false;
    renderAnchor(v.anchor);
    lines(v.settings, v.forwarders);
    refreshUi();
  }).fail((e) => showError(e.message));

  live.status.draw((s) => {
    $('module-version').textContent = s.module_version || '—';
    $('unbound-version').textContent = s.version || '—';
    $('line-about').textContent = `${s.module_version || '—'} · Unbound ${s.version || '—'}`;
  });

  // Run a ctl.sh action that answers with {ok, ...} behind the busy overlay,
  // re-read the settings before the overlay goes away, then report the
  // result: true, false (tried and failed, e.g. rolled back) or 'refused'
  // (nothing was changed). AFTER, if given, also runs before the overlay
  // goes, unless refused. ALL: the action replaced every setting, so nothing
  // chosen before counts any more.
  async function run(text, args, okText, { after, all } = {}) {
    $('apply-error').hidden = true;
    let r;
    try {
      r = await cover(text, async () => {
        let refused = true;
        try {
          const res = await ctlResult(...args);
          refused = false;
          whole = !!all && res.ok;
          return res;
        } finally {
          await live.settings.refresh();
          if (after && !refused) await after();
        }
      });
    } catch (e) {
      showError(e.message);
      return 'refused';
    }
    if (r === undefined) return false;
    if (r.ok) toast(typeof okText === 'function' ? okText(r) : okText);
    else showError(r.error || 'Not applied.');
    return r.ok;
  }

  async function apply() {
    const c = changes();
    if (!c.length) return;
    const restart = c.some((kv) => !NO_RESTART.includes(kv.split('=')[0]));
    const ok = await run(restart ? 'Applying…' : 'Saving…', ['settings-apply', ...c],
      (r) => (r.applied ? 'Applied' : 'Saved; used when Unbound starts'));
    if (ok === true) {
      openRow = null;
      drawServers();
      field('REBIND_ALLOW').value = domainLines(get('REBIND_ALLOW'));
    }
  }

  // --- custom.conf ------------------------------------------------------------------------

  let customRead = null; // as last read: another text in the field is a draft

  async function loadCustom() {
    try {
      const text = await ctl('custom-get');
      customRead = null;
      $('custom-conf').value = text;
      customRead = $('custom-conf').value;
    } catch (e) {
      toast(e.message, true);
    }
  }

  async function saveCustom() {
    const text = $('custom-conf').value || '\n';
    const b64 = btoa(unescape(encodeURIComponent(text)));
    await run('Saving custom.conf…', ['custom-set', b64],
      (r) => (r.applied ? 'custom.conf applied' : 'custom.conf saved'),
      // After a rollback this shows the restored file. A refused draft stays
      // in the editor, to be corrected.
      { after: loadCustom });
  }

  Nav.onShow((page) => {
    refreshUi();
    if (page === 'settings/advanced' && (customRead === null || $('custom-conf').value === customRead)) loadCustom();
  });

  form.addEventListener('input', refreshUi);
  form.addEventListener('change', refreshUi);
  form.addEventListener('submit', (e) => e.preventDefault());
  $('apply-btn').addEventListener('click', apply);
  $('discard-btn').addEventListener('click', () => {
    fill(live.settings.value, null);
    $('apply-error').hidden = true;
    refreshUi();
  });
  $('anchor-update').addEventListener('click', () => run('Checking the trust anchor with IANA…',
    ['anchor-update'], (r) => (r.changed === false ? 'The trust anchor is up to date' : 'Trust anchor updated')));
  $('anchor-reset-slot').replaceWith(confirmButton('Reset to built-in',
    () => run('Restoring the built-in trust anchor…', ['anchor-reset'], 'Built-in trust anchor restored'),
    { class: 'btn', text: 'Reset to built-in', armedText: 'Tap again to reset' }));
  $('defaults-slot').replaceWith(confirmButton('Restore all defaults',
    () => run('Restoring defaults…', ['settings-reset'], 'All settings are back to their defaults', { all: true }),
    { class: 'btn', text: 'Restore all defaults', armedText: 'Tap again to restore' }));
  $('custom-save').addEventListener('click', saveCustom);

  return { run, loadCustom };
})();
