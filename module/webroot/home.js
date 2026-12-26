'use strict';

// Home: the state, three numbers, the network and what was blocked last;
// and its page "This network".
(() => {
  // --- status ------------------------------------------------------------------

  // state: the dot's colour, the headline and the line below it.
  function state(s) {
    const failClosed = s.redirect_active && s.redirect_enabled && s.network_fallback === false;
    if (!s.running) {
      // Falling back is off: the redirect stays while Unbound is down.
      if (failClosed) return ['bad', 'DNS blocked', 'Unbound is not running, and falling back to the network\'s DNS is off, so lookups fail until it runs again.'];
      return ['bad', s.daemon ? 'Starting… / not running' : 'Not running', 'Apps use the network\'s DNS while Unbound is down.'];
    }
    // Falling back is off: the redirect is there before Unbound answers.
    if (s.starting && failClosed) return ['warn', 'Starting', 'Unbound is starting. Falling back to the network\'s DNS is off, so lookups fail until it answers.'];
    // Still blocking through the network's DNS servers (amber), or not
    // blocking at all (red): held off, or DNS failing with falling back off.
    if (s.health_error && s.redirect_enabled) {
      return [s.network_dns ? 'warn' : 'bad',
        s.network_dns ? 'Network DNS fallback' : s.bypassed ? 'Not blocking' : 'Cannot resolve on this network',
        s.health_error];
    }
    if (s.redirect_active) return ['ok', 'Protecting all DNS', s.resolver_label || 'Recursive'];
    return ['warn', 'Redirect off', s.redirect_enabled
      ? 'Unbound is running; applying the redirect…'
      : 'Unbound is running, but apps use the network\'s DNS. Turn it back on after signing in to Wi-Fi.'];
  }

  function warnings(s) {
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
    return w;
  }

  function showState(level, text, sub) {
    $('status-dot').className = `dot ${level}`;
    $('status-text').textContent = text;
    $('status-sub').textContent = sub;
  }

  // Six digits and more would not fit three in a row.
  const compact = new Intl.NumberFormat(undefined, { notation: 'compact', maximumFractionDigits: 1 });
  const short = (n) => (n < 100000 ? nf : compact).format(n);

  // netKey: the status fields the network's line also depends on.
  const netKey = (s) => [s.running, s.redirect_enabled, s.redirect_active, s.bypassed,
    s.network_dns, s.health_error, s.resolver, s.private_dns].join('|');

  live.status.draw((s, before) => {
    showState(...state(s));
    const sw = $('redirect-switch');
    sw.disabled = false;
    if (!acting) sw.checked = s.redirect_enabled;
    $('num-queries').textContent = short(s.queries || 0);
    $('num-blocked').textContent = s.blocked_recording ? short(s.blocked_lookups || 0) : 'Off';
    $('num-cache').textContent = s.queries ? `${Math.round((100 * s.cache_hits) / s.queries)}%` : '—';
    $('warnings').replaceChildren(...warnings(s).map(([k, m]) => el('p', { class: `notice ${k}` }, m)));
    // The network's line at once, not at its own slower poll.
    if (before && netKey(before) !== netKey(s) && live.network.wanted()) live.network.refresh();
    if (!s.blocked_recording) $('recent').hidden = true;
    else if ((!before || !before.blocked_recording) && live.blocked.wanted()) live.blocked.refresh();
  }).fail((e) => {
    showState('bad', 'Cannot reach the module', e.message);
    $('redirect-switch').disabled = true;
  });

  $('redirect-switch').addEventListener('change', (ev) => {
    const on = ev.target.checked;
    act(() => ctl('redirect', on ? 'on' : 'off'), on ? 'Redirect on' : 'Redirect off: apps use the network\'s DNS');
  });

  // --- recently blocked ----------------------------------------------------------

  live.blocked.draw((b) => {
    $('recent').hidden = !b.on || !b.names.length;
    $('recent-list').replaceChildren(...b.names.slice(0, 3).map((n) => el('li', {},
      el('div', { class: 'item-main' },
        el('div', { class: 'item-title' }, n.name),
        el('div', { class: 'item-sub' }, n.last)),
      el('span', { class: 'blk-count' }, `×${nf.format(n.count)}`))));
  });

  // --- the network ---------------------------------------------------------------

  const TLS_WORDS = {
    ok: 'works', cut: 'cut off during the handshake', port: 'no connection', cert: 'certificate not valid',
  };

  function clockTime(ts) {
    return new Date(ts * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
  }

  const li = (level, text) => el('li', {}, el('span', { class: `dot ${level}`, 'aria-hidden': 'true' }), text);

  function asks(u) {
    const st = live.status.value;
    return {
      own: u.want === 'Recursive' ? 'the internet\'s DNS servers itself (Recursive)' : u.want,
      network: `the network's DNS${u.network_dns ? ` (${u.network_dns.split(' ').join(', ')})` : ''}${u.since ? `, since ${clockTime(u.since)}` : ''}`,
      held: `nothing: apps use the network's DNS without blocking${u.since ? `, since ${clockTime(u.since)}` : ''}`,
      off: 'nothing: the redirect is off',
      down: st && st.redirect_active && st.network_fallback === false
        ? 'nothing: DNS is blocked until Unbound runs' : 'nothing: Unbound is not running',
    }[u.now] || u.now;
  }

  live.network.draw((n) => {
    const net = n.network;
    const u = n.upstream;
    $('net-dot').className = `dot ${n.summary.level}`;
    $('net-line').textContent = n.summary.text;
    $('net-asks').textContent = `Unbound asks ${asks(u)}`;

    const kv = $('net-kv');
    kv.replaceChildren();
    const row = (k, v) => kv.append(el('dt', {}, k), el('dd', {}, v));
    row('Connected to', net.dns ? `${net.type} · its DNS ${net.dns.split(' ').join(', ')}` : net.type);
    row('State', n.summary.text.split(' · ').slice(1).join(' · ') || n.summary.text);
    row('Unbound asks', asks(u));
    if (u.now !== 'own') row('Settings ask for', u.want);
    if (n.local_names) row('Local names', n.local_names);

    const notes = $('net-notes');
    notes.replaceChildren();
    const note = (cls, text) => notes.append(el('p', { class: cls ? `notice ${cls}` : 'muted small' }, text));
    if (net.captive) note('warn', 'This network wants you to sign in (a captive portal). DNS may fail until you do.');
    if (n.private_dns && !['off', 'null', ''].includes(n.private_dns)) note('warn', 'Private DNS is on in Android\'s settings. Apps\' DNS goes around Unbound, so nothing is blocked.');
    if (n.spoof_last && Date.now() / 1000 - n.spoof_last < 86400) {
      note('warn', `At ${clockTime(n.spoof_last)}, Unbound got a flood of forged replies, a sign that someone tried to poison its cache. It emptied the cache (and the saved copy) to be safe. If this keeps happening on one network, avoid it or use an encrypted resolver.`);
    }
    if (n.name_hidden) note('', 'This network blocks encrypted DNS by the server\'s name, so the name is hidden here and your lookups stay encrypted. Servers that need it, such as NextDNS and ControlD, don\'t answer until you are on another network.');
    if (n.dot_blocked) {
      note('warn', `This network blocks encrypted DNS, and hiding the server's name did not help. ${{
        network: 'The network\'s own DNS answers for now: your blocklists still work, but the network can see your lookups.',
        held: 'Apps use the network\'s DNS for now, without blocking.',
      }[u.now] || 'Lookups fail here, because falling back to the network\'s DNS is off.'}`);
    }
    if (net.vpn) note('', 'A VPN is on. Apps whose traffic goes through it may use the VPN\'s DNS instead of Unbound.');
    if (net.nat64) note('', 'IPv6-only network: IPv4 reaches the internet through NAT64.');

    // The encrypted DNS check: shown with an encrypted resolver, or a check of one.
    const c = n.check;
    const show = u.want !== 'Recursive' || (c && c.resolver !== 'recursive');
    $('net-check').hidden = !show;
    const list = $('net-checks');
    list.replaceChildren();
    if (c && show) {
      for (const sv of c.servers) {
        const cut = sv.named === 'port' && sv.bare !== 'ok';
        list.append(li(cut ? 'bad' : 'ok', `Port ${sv.port} on ${sv.addr} (${sv.name}): ${cut ? 'no connection' : 'reachable'}`));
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
    $('net-fix').hidden = !(c && n.check_current && c.verdict === 'sni' && !n.hide_sni && !n.name_hidden && !n.dot_blocked);

    $('net-events').replaceChildren(...(n.events.length
      ? n.events.map((e) => el('li', { title: e.time }, `${e.time.slice(11, 16)} · ${e.text}`))
      : [el('li', {}, 'Nothing yet.')]));
  }).fail((e) => {
    $('net-dot').className = 'dot bad';
    $('net-line').textContent = `Network: ${e.message}`;
    $('net-asks').textContent = '';
  });

  async function check() {
    $('net-check-when').textContent = 'Checking…';
    $('net-check-btn').disabled = true;
    await ctl('netcheck');
  }
  $('net-check-btn').addEventListener('click', async () => {
    await check().catch((e) => toast(e.message, true));
    await live.network.refresh();
  });
  $('net-fix-btn').addEventListener('click', () => act(async () => {
    await setNow('HIDE_SNI', 1);
    await check();
  }, 'Hide server name is on'));
})();
