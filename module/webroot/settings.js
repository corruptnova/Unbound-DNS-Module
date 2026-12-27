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
  const field = (key) => form.elements[key];

  // One domain per line <-> ctl.sh's "a,b", in the form it keeps them.
  const domains = (text) => [...new Set(text.toLowerCase().split(/[\s,]+/)
    .map((domain) => domain.replace(/^\*\./, '').replace(/\.$/, '')).filter(Boolean))].join(',');
  const domainLines = (list) => list.replaceAll(',', '\n');

  function get(key) {
    const input = field(key);
    if (key === 'REBIND_ALLOW') return domains(input.value);
    if (input instanceof RadioNodeList) return input.value;
    return input.type === 'checkbox' ? (input.checked ? '1' : '0') : String(input.value).trim();
  }
  function put(key, value) {
    const input = field(key);
    // As it is typed (an empty line, say) unless it says something else.
    if (key === 'REBIND_ALLOW') { if (get(key) !== value) input.value = domainLines(value); }
    else if (input instanceof RadioNodeList || input.type !== 'checkbox') input.value = value;
    else input.checked = value === '1';
  }

  // --- your servers: a row each, or as text -------------------------------------------

  let rows = [];        // {addr, name}
  let openRow = null;   // the one being edited
  let asText = false;

  // "address tls-name" lines <-> ctl.sh's "address#tls-name" items.
  const fromText = (text) => text.split('\n').map((line) => line.trim()).filter(Boolean).map((line) => {
    if (line.includes('#')) return line.replace(/\s+/g, '');
    const [addr, name] = line.split(/\s+/);
    return name ? `${addr}#${name}` : addr;
  });
  const servers = () => (asText ? fromText($('forwarders').value)
    : rows.filter((row) => row.addr || row.name).map((row) => (row.name ? `${row.addr}#${row.name}` : row.addr)));

  function setServers(list) {
    rows = list.map((server) => { const [addr, name = ''] = server.split('#'); return { addr, name }; });
    openRow = null;
    $('forwarders').value = list.map((server) => server.replace('#', ' ')).join('\n');
    drawServers();
  }

  function serverItem(row) {
    const title = el('span', { class: 'item-title block' });
    const details = el('span', { class: 'item-sub block' });
    const head = el('button', { type: 'button', class: 'item-main item-open', 'aria-expanded': String(row === openRow) }, title, details);
    const texts = () => {
      title.textContent = row.addr || 'New server';
      details.textContent = row.name || 'No name yet';
    };
    texts();
    head.addEventListener('click', () => { openRow = row === openRow ? null : row; drawServers(); });
    const item = el('li', { class: 'wrap' }, head);
    if (row !== openRow) return item;
    const textField = (key, label, hint) => {
      const input = el('input', { type: 'text', inputmode: 'url', placeholder: hint, 'aria-label': label, autocapitalize: 'off', spellcheck: 'false' });
      input.value = row[key];
      input.addEventListener('input', () => { row[key] = input.value.trim(); texts(); });
      return el('label', { class: 'field' }, label, input);
    };
    item.append(el('div', { class: 'item-more' },
      textField('addr', 'Address, port optional (address@853)', '9.9.9.9'),
      textField('name', 'TLS name', 'dns.quad9.net'),
      el('button', {
        type: 'button', class: 'btn', onclick: () => {
          rows = rows.filter((other) => other !== row);
          openRow = null;
          drawServers();
          refreshUi();
        },
      }, 'Remove')));
    return item;
  }

  function drawServers() {
    // One left empty goes once it is closed.
    rows = rows.filter((row) => row === openRow || row.addr || row.name);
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
    const saved = live.settings.value;
    if (!saved) return [];
    const changed = KEYS.filter((key) => get(key) !== saved.settings[key]).map((key) => `${key}=${get(key)}`);
    const list = servers().join(',');
    if (get('RESOLVER') === 'custom' && list !== saved.forwarders.join(',')) changed.push(`FORWARDERS=${list}`);
    return changed;
  }

  function refreshUi() {
    const unsaved = changes().length;
    $('tab-settings').classList.toggle('dirty', unsaved > 0);
    const showBar = unsaved > 0 && Nav.page !== null && Nav.tab === 'settings';
    $('apply-bar').hidden = !showBar;
    document.body.classList.toggle('unsaved', showBar);
    $('apply-summary').textContent = count(unsaved, 'unsaved change');
    $('custom-servers').hidden = get('RESOLVER') !== 'custom';
    field('DNSSEC_PERMISSIVE').disabled = get('DNSSEC') !== '1';
    field('HIDE_SNI').disabled = get('RESOLVER') === 'recursive';
    $('dnssec-off-warning').hidden = get('DNSSEC') === '1';
    $('rebind-allow').hidden = get('REBIND_PROTECT') !== '1';
  }

  function renderAnchor(anchor) {
    const keys = (anchor.keys || []).map((key) => `${key.id}${key.state ? ` (${key.state.toLowerCase()})` : ''}`);
    const when = anchor.last_success ? `last confirmed ${ago(anchor.last_success)}`
      : (anchor.modified ? `file changed ${ago(anchor.modified)}` : 'not checked yet');
    $('anchor-status').textContent = keys.length
      ? `Root keys ${keys.join(', ')} · ${when}`
      : 'No root key found. Use "Reset to built-in".';
  }

  const RESOLVER_NAMES = { recursive: 'Recursive', cloudflare: 'Cloudflare', quad9: 'Quad9', controld: 'ControlD free' };
  const CACHE_NAMES = { small: 'Small', medium: 'Medium', large: 'Large' };

  // What each page of the list is set to now.
  function showSummaries(settings, forwarders) {
    const isOn = (key) => settings[key] === '1';
    const onOff = (key) => (isOn(key) ? 'on' : 'off');

    const resolver = settings.RESOLVER === 'custom' ? `Custom · ${count(forwarders.length, 'server')}`
      : RESOLVER_NAMES[settings.RESOLVER] || settings.RESOLVER;
    const nameHidden = settings.RESOLVER !== 'recursive' && isOn('HIDE_SNI');
    $('line-dns').textContent = resolver + (nameHidden ? ' · server name hidden' : '');

    const dnssec = isOn('DNSSEC') && isOn('DNSSEC_PERMISSIVE') ? 'only logs failures' : onOff('DNSSEC');
    const exceptions = isOn('REBIND_PROTECT') && settings.REBIND_ALLOW
      ? `, ${count(settings.REBIND_ALLOW.split(',').length, 'exception')}` : '';
    $('line-privacy').textContent = `DNSSEC ${dnssec} · rebinding protection ${onOff('REBIND_PROTECT')}${exceptions}`;

    $('line-networks').textContent = `IPv6 ${onOff('UPSTREAM_IPV6')} · local names ${onOff('LOCAL_NAMES')} · fallback ${onOff('NETWORK_FALLBACK')}`;
    $('line-cache').textContent = `${CACHE_NAMES[settings.CACHE_SIZE] || settings.CACHE_SIZE} cache${isOn('CACHE_KEEP') ? ', kept across restarts' : ''}`;
  }

  function showError(message) {
    const box = $('apply-error');
    box.textContent = message;
    box.hidden = false;
    scrollTo({ top: 0, behavior: 'smooth' });
  }

  // --- read, apply ----------------------------------------------------------------------

  let whole = false; // the next read replaces what is not applied yet, too

  function fill(answer, before) {
    for (const key of KEYS) if (!before || get(key) === before.settings[key]) put(key, answer.settings[key]);
    const list = answer.forwarders.join(',');
    const shown = servers().join(',');
    if (!before || (shown === before.forwarders.join(',') && shown !== list)) setServers(answer.forwarders);
  }

  live.settings.draw((answer, before) => {
    form.classList.remove('loading');
    fill(answer, whole ? null : before);
    whole = false;
    renderAnchor(answer.anchor);
    showSummaries(answer.settings, answer.forwarders);
    refreshUi();
  }).fail((error) => showError(error.message));

  live.status.draw((status) => {
    $('module-version').textContent = status.module_version || '—';
    $('unbound-version').textContent = status.version || '—';
    $('line-about').textContent = `${status.module_version || '—'} · Unbound ${status.version || '—'}`;
  });

  // Run a ctl.sh action that answers with {ok, ...} behind the busy overlay,
  // re-read the settings before the overlay goes away, then report the
  // result: true, false (tried and failed, e.g. rolled back) or 'refused'
  // (nothing was changed). AFTER, if given, also runs before the overlay
  // goes, unless refused. ALL: the action replaced every setting, so nothing
  // chosen before counts any more.
  async function run(text, args, okText, { after, all } = {}) {
    $('apply-error').hidden = true;
    let result;
    try {
      result = await cover(text, async () => {
        let refused = true;
        try {
          const answer = await ctlResult(...args);
          refused = false;
          whole = !!all && answer.ok;
          return answer;
        } finally {
          await live.settings.refresh();
          if (after && !refused) await after();
        }
      });
    } catch (error) {
      showError(error.message);
      return 'refused';
    }
    if (result === undefined) return false;
    if (result.ok) toast(typeof okText === 'function' ? okText(result) : okText);
    else showError(result.error || 'Not applied.');
    return result.ok;
  }

  async function apply() {
    const changed = changes();
    if (!changed.length) return;
    const restart = changed.some((change) => !NO_RESTART.includes(change.split('=')[0]));
    const ok = await run(restart ? 'Applying…' : 'Saving…', ['settings-apply', ...changed],
      (result) => (result.applied ? 'Applied' : 'Saved; used when Unbound starts'));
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
    } catch (error) {
      toast(error.message, true);
    }
  }

  async function saveCustom() {
    const text = $('custom-conf').value || '\n';
    const b64 = btoa(unescape(encodeURIComponent(text)));
    await run('Saving custom.conf…', ['custom-set', b64],
      (result) => (result.applied ? 'custom.conf applied' : 'custom.conf saved'),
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
  form.addEventListener('submit', (event) => event.preventDefault());
  $('apply-btn').addEventListener('click', apply);
  $('discard-btn').addEventListener('click', () => {
    fill(live.settings.value, null);
    $('apply-error').hidden = true;
    refreshUi();
  });
  $('anchor-update').addEventListener('click', () => run('Checking the trust anchor with IANA…',
    ['anchor-update'], (result) => (result.changed === false ? 'The trust anchor is up to date' : 'Trust anchor updated')));
  $('anchor-reset-slot').replaceWith(confirmButton('Reset to built-in',
    () => run('Restoring the built-in trust anchor…', ['anchor-reset'], 'Built-in trust anchor restored'),
    { class: 'btn', text: 'Reset to built-in', armedText: 'Tap again to reset' }));
  $('defaults-slot').replaceWith(confirmButton('Restore all defaults',
    () => run('Restoring defaults…', ['settings-reset'], 'All settings are back to their defaults', { all: true }),
    { class: 'btn', text: 'Restore all defaults', armedText: 'Tap again to restore' }));
  $('custom-save').addEventListener('click', saveCustom);

  return { run, loadCustom };
})();
