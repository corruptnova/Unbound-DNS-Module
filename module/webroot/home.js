'use strict';

// Home: the state, three numbers, the network and what was blocked last;
// and its page "This network".
(() => {
  // --- status ------------------------------------------------------------------

  // state: the dot's colour, the headline and the line below it.
  function state(status) {
    const failClosed = status.redirect_active && status.redirect_enabled && status.network_fallback === false;
    if (!status.running) {
      // Falling back is off: the redirect stays while Unbound is down.
      if (failClosed) return ['bad', 'DNS blocked', 'Unbound is not running, and falling back to the network\'s DNS is off, so lookups fail until it runs again.'];
      return ['bad', status.daemon ? 'Starting… / not running' : 'Not running', 'Apps use the network\'s DNS while Unbound is down.'];
    }
    // Falling back is off: the redirect is there before Unbound answers.
    if (status.starting && failClosed) return ['warn', 'Starting', 'Unbound is starting. Falling back to the network\'s DNS is off, so lookups fail until it answers.'];
    // Still blocking through the network's DNS servers (amber), or not
    // blocking at all (red): held off, or DNS failing with falling back off.
    if (status.health_error && status.redirect_enabled) {
      // Both while the switch to the network's servers is only being tried.
      if (status.network_dns && !status.bypassed) return ['warn', 'Network DNS fallback', status.health_error];
      return ['bad', status.bypassed ? 'Not blocking' : 'Cannot resolve on this network', status.health_error];
    }
    if (status.redirect_active) return ['ok', 'Protecting all DNS', status.resolver_label || 'Recursive'];
    return ['warn', 'Redirect off', status.redirect_enabled
      ? 'Unbound is running; applying the redirect…'
      : 'Unbound is running, but apps use the network\'s DNS. Turn it back on after signing in to Wi-Fi.'];
  }

  // Private DNS, turned on while the module runs: see _network_all_good in
  // netcheck.sh. privateDnsOn MODE: how bad that is; '' when it is off.
  const PRIVATE_DNS = 'Private DNS is on in Android\'s settings. It doesn\'t work together with this module: lookups can fail, or go around Unbound. Set it to Off.';
  function privateDnsOn(mode) {
    if (!mode || mode === 'off' || mode === 'null') return '';
    return mode === 'hostname' ? 'bad' : 'warn';
  }

  // warnings: what the owner should know, each [level, text] and, where one
  // press does something about it, [label, action, what to say once done].
  function warnings(status) {
    const found = [];
    if (status.error && !status.running) found.push(['bad', `Unbound failed to start: ${status.error}`]);
    if (status.redirect_active && privateDnsOn(status.private_dns)) found.push([privateDnsOn(status.private_dns), PRIVATE_DNS]);
    if (status.redirect_active && status.ipv6 === 'unsupported')
      found.push(['warn', 'This kernel cannot redirect IPv6 DNS, so IPv6 DNS servers are used directly.']);
    if (status.redirect_active && status.ipv6 === 'blocked')
      found.push(['warn', 'This kernel cannot redirect IPv6 DNS, and falling back to the network\'s DNS is off, so IPv6 DNS is blocked. Apps use IPv4 DNS servers; on an IPv6-only network, lookups fail.']);
    if (status.custom_refused)
      found.push(['warn', `Your custom.conf is not used: it sets ${status.custom_refused.split(' ').join(', ')}, which the module keeps to hold Unbound chrooted, unprivileged and on this phone only. Remove those lines in Settings → Advanced.`]);
    if (status.localnet_off)
      found.push(['warn', 'Android crashed and restarted while Unbound was allowed onto your local network. In case that was why, this is switched off now: a DNS server or a blocklist at home cannot be reached until you allow it again.',
        ['Allow again', () => ctl('localnet-allow'), 'Allowed again']]);
    if (status.blocklist_error) found.push(['bad', status.blocklist_error]);
    if (status.blocked > 500000)
      found.push(['warn', `${numbers.format(status.blocked)} blocked domains use a lot of memory (about ${Math.round(status.blocked * 0.4 / 1024)} MB). Consider fewer or smaller lists.`]);
    return found;
  }

  function warningBox([level, text, button]) {
    if (!button) return el('p', { class: `notice ${level}` }, text);
    const [label, action, done] = button;
    return el('div', { class: `notice ${level}` }, text,
      el('button', { type: 'button', class: 'btn text', onclick: () => act(action, done) }, label));
  }

  // Drawn again only when something changed: a button stays under the finger.
  let warningsShown = '';
  function showWarnings(found) {
    const key = JSON.stringify(found.map(([level, text]) => [level, text]));
    if (key === warningsShown) return;
    warningsShown = key;
    $('warnings').replaceChildren(...found.map(warningBox));
  }

  function showState(level, text, details) {
    $('status-dot').className = `dot ${level}`;
    $('status-text').textContent = text;
    $('status-sub').textContent = details;
  }

  // Six digits and more would not fit three in a row.
  const compact = new Intl.NumberFormat(undefined, { notation: 'compact', maximumFractionDigits: 1 });
  const short = (number) => (number < 100000 ? numbers : compact).format(number);

  // netKey: the status fields the network's line also depends on.
  const netKey = (status) => [status.running, status.redirect_enabled, status.redirect_active, status.bypassed,
    status.network_dns, status.health_error, status.resolver, status.private_dns].join('|');

  live.status.draw((status, before) => {
    showState(...state(status));
    const toggle = $('redirect-switch');
    toggle.disabled = false;
    if (!acting) toggle.checked = status.redirect_enabled;
    $('num-queries').textContent = short(status.queries || 0);
    $('num-blocked').textContent = status.blocked_recording ? short(status.blocked_lookups || 0) : 'Off';
    $('num-cache').textContent = status.queries ? `${Math.round((100 * status.cache_hits) / status.queries)}%` : '—';
    showWarnings(warnings(status));
    // The network's line at once, not at its own slower poll.
    if (before && netKey(before) !== netKey(status) && live.network.wanted()) live.network.refresh();
    if (!status.blocked_recording) $('recent').hidden = true;
    else if ((!before || !before.blocked_recording) && live.blocked.wanted()) live.blocked.refresh();
  }).fail((error) => {
    showState('bad', 'Cannot reach the module', error.message);
    $('redirect-switch').disabled = true;
  });

  $('redirect-switch').addEventListener('change', (event) => {
    const on = event.target.checked;
    act(() => ctl('redirect', on ? 'on' : 'off'), on ? 'Redirect on' : 'Redirect off: apps use the network\'s DNS');
  });

  // --- recently blocked ----------------------------------------------------------

  live.blocked.draw((blocked) => {
    $('recent').hidden = !blocked.on || !blocked.names.length;
    $('recent-list').replaceChildren(...blocked.names.slice(0, 3).map((lookup) => el('li', {},
      el('div', { class: 'item-main' },
        el('div', { class: 'item-title' }, lookup.name),
        el('div', { class: 'item-sub' }, lookup.last)),
      el('span', { class: 'blk-count' }, `×${numbers.format(lookup.count)}`))));
  });

  // --- the network ---------------------------------------------------------------

  const TLS_WORDS = {
    ok: 'works', cut: 'cut off during the handshake', port: 'no connection', cert: 'certificate not valid',
  };

  function clockTime(epoch) {
    return new Date(epoch * 1000).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
  }

  const checkItem = (level, text) => el('li', {}, el('span', { class: `dot ${level}`, 'aria-hidden': 'true' }), text);

  // whomAsked UPSTREAM: whom Unbound asks now, in words.
  function whomAsked(upstream) {
    const status = live.status.value;
    const since = upstream.since ? `, since ${clockTime(upstream.since)}` : '';
    const servers = upstream.network_dns ? ` (${upstream.network_dns.split(' ').join(', ')})` : '';
    const isBlocked = status && status.redirect_active && status.network_fallback === false;
    return {
      own: upstream.want === 'Recursive' ? 'the internet\'s DNS servers itself (Recursive)' : upstream.want,
      network: `the network's DNS${servers}${since}`,
      held: `nothing: apps use the network's DNS without blocking${since}`,
      off: 'nothing: the redirect is off',
      down: isBlocked ? 'nothing: DNS is blocked until Unbound runs' : 'nothing: Unbound is not running',
    }[upstream.now] || upstream.now;
  }

  // drawFacts: the network and the resolver, a line each.
  function drawFacts({ network, upstream, summary, local_names: localNames }) {
    const facts = $('net-kv');
    facts.replaceChildren();
    const fact = (label, value) => facts.append(el('dt', {}, label), el('dd', {}, value));
    fact('Connected to', network.dns
      ? `${network.type} · its DNS ${network.dns.split(' ').join(', ')}` : network.type);
    fact('State', summary.text.split(' · ').slice(1).join(' · ') || summary.text);
    fact('Unbound asks', whomAsked(upstream));
    if (upstream.now !== 'own') fact('Settings ask for', upstream.want);
    if (localNames) fact('Local names', localNames);
  }

  // drawNotes: what is out of the ordinary here.
  function drawNotes(answer) {
    const { network, upstream } = answer;
    const notes = $('net-notes');
    notes.replaceChildren();
    const note = (level, text) => {
      notes.append(el('p', { class: level ? `notice ${level}` : 'muted small' }, text));
    };
    if (network.captive) note('warn', 'This network wants you to sign in (a captive portal). DNS may fail until you do.');
    if (privateDnsOn(answer.private_dns) && ['own', 'network'].includes(upstream.now)) note(privateDnsOn(answer.private_dns), PRIVATE_DNS);
    if (answer.spoof_last && Date.now() / 1000 - answer.spoof_last < 86400) {
      note('warn', `At ${clockTime(answer.spoof_last)}, Unbound got a flood of forged replies, a sign that someone tried to poison its cache. It emptied the cache (and the saved copy) to be safe. If this keeps happening on one network, avoid it or use an encrypted resolver.`);
    }
    if (answer.name_hidden) {
      note('', 'This network blocks encrypted DNS by the server\'s name, so the name is hidden here and your lookups stay encrypted. Servers that need it, such as NextDNS and ControlD, don\'t answer until you are on another network.');
      if (answer.remembered) note('', 'The module remembers that, and hides the name from the start when you are back here.');
    }
    $('net-forget').hidden = !answer.remembered;
    if (answer.dot_blocked) {
      note('warn', `This network blocks encrypted DNS, and hiding the server's name did not help. ${{
        network: 'The network\'s own DNS answers for now: your blocklists still work, but the network can see your lookups.',
        held: 'Apps use the network\'s DNS for now, without blocking.',
      }[upstream.now] || 'Lookups fail here, because falling back to the network\'s DNS is off.'}`);
    }
    if (network.vpn) note('', 'A VPN is on. Apps whose traffic goes through it may use the VPN\'s DNS instead of Unbound.');
    if (network.nat64) note('', 'IPv6-only network: IPv4 reaches the internet through NAT64.');
  }

  // drawCheck: the encrypted DNS check: shown with an encrypted resolver, or a
  // check of one.
  function drawCheck(answer) {
    const { check: lastCheck, check_current: isCurrent, check_running: isRunning } = answer;
    const show = answer.upstream.want !== 'Recursive' || (lastCheck && lastCheck.resolver !== 'recursive');
    $('net-check').hidden = !show;
    $('net-checks').replaceChildren(...(lastCheck && show
      ? [...lastCheck.servers.flatMap(serverItems), clockItem(lastCheck.clock)] : []));
    $('net-verdict').textContent = lastCheck ? lastCheck.text : 'Not checked yet on this network.';
    let when = '';
    if (isRunning) when = 'Checking…';
    else if (lastCheck) when = `Checked ${ago(lastCheck.time)}${isCurrent ? '' : ', on an earlier network'}`;
    $('net-check-when').textContent = when;
    $('net-check-btn').disabled = isRunning;
    // Hiding the name helps, and is neither on nor tried yet.
    const canFix = lastCheck && isCurrent && lastCheck.verdict === 'sni'
      && !answer.hide_sni && !answer.name_hidden && !answer.dot_blocked;
    $('net-fix').hidden = !canFix;
  }

  // serverItems: how far the check got with one server. "bare": without its
  // name, "-" when that was not tried.
  function serverItems({ addr, port, name, named, bare }) {
    const unreachable = named === 'port' && bare !== 'ok';
    const items = [
      checkItem(unreachable ? 'bad' : 'ok', `Port ${port} on ${addr} (${name}): ${unreachable ? 'no connection' : 'reachable'}`),
      checkItem(named === 'ok' ? 'ok' : 'bad', `With the server's name: ${TLS_WORDS[named] || named}`),
    ];
    if (bare !== '-') items.push(checkItem(bare === 'ok' ? 'ok' : 'bad', `Without the name: ${TLS_WORDS[bare] || bare}`));
    return items;
  }

  // clockItem SECONDS: how far the phone's clock is ahead; null: not known.
  function clockItem(seconds) {
    if (seconds === null) return checkItem('', 'Phone clock: could not be checked');
    if (Math.abs(seconds) <= 300) return checkItem('ok', 'Phone clock: right');
    const minutes = Math.round(Math.abs(seconds) / 60);
    return checkItem('bad', `Phone clock: ${minutes} min ${seconds > 0 ? 'ahead' : 'behind'}`);
  }

  live.network.draw((answer) => {
    $('net-dot').className = `dot ${answer.summary.level}`;
    $('net-line').textContent = answer.summary.text;
    $('net-asks').textContent = `Unbound asks ${whomAsked(answer.upstream)}`;
    drawFacts(answer);
    drawNotes(answer);
    drawCheck(answer);
    $('net-events').replaceChildren(...(answer.events.length
      ? answer.events.map((event) => el('li', { title: event.time }, `${event.time.slice(11, 16)} · ${event.text}`))
      : [el('li', {}, 'Nothing yet.')]));
  }).fail((error) => {
    $('net-dot').className = 'dot bad';
    $('net-line').textContent = `Network: ${error.message}`;
    $('net-asks').textContent = '';
  });

  async function check() {
    $('net-check-when').textContent = 'Checking…';
    $('net-check-btn').disabled = true;
    await ctl('netcheck');
  }
  $('net-check-btn').addEventListener('click', async () => {
    await check().catch((error) => toast(error.message, true));
    await live.network.refresh();
  });
  $('net-forget-btn').addEventListener('click', () => act(
    () => ctl('network-forget'), 'Network forgotten. The server\'s name is sent again.'));
  $('net-fix-btn').addEventListener('click', () => act(async () => {
    await setNow('HIDE_SNI', 1);
    await check();
  }, 'Hide server name is on'));
})();
