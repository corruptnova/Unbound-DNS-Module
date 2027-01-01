// Home and This network: the states, the warnings, the network's line and
// details, the encrypted DNS check.
'use strict';

const fs = require('fs');
const path = require('path');

require('./harness.cjs')(async (t) => {
  const { page, check } = t;
  const status = (text, timeout = 20000) => t.is('#status-text', text, timeout);
  const line = (text, timeout = 20000) => t.is('#net-line', text, timeout);
  const lineEnds = (text, timeout = 6000) => t.until((x) => document.getElementById('net-line').textContent.endsWith(x), text, timeout);
  const network = async () => { await t.tab('home'); await page.click('#net-link'); await t.idle(); };
  const killUnbound = () => process.kill(Number(t.file('run/unbound.pid')));

  check('status: the good state names the resolver', (await t.text('#status-sub')) === 'Recursive (on this phone)', await t.text('#status-sub'));
  check('status: the switch is on', await page.isChecked('#redirect-switch'));
  check('numbers: Blocked reads Off while recording is off', (await t.text('#num-blocked')) === 'Off');
  check('recently blocked: not while recording is off', await page.isHidden('#recent'));
  if (t.scheme === 'dark') return; // the rest is about the module's states: once

  // Redirect off and on.
  await page.click('label.switch:has(#redirect-switch)');
  check('redirect turned off', await status('Redirect off') && !(await page.isChecked('#redirect-switch')));
  await page.click('label.switch:has(#redirect-switch)');
  check('redirect turned back on', await status('Protecting all DNS') && await page.isChecked('#redirect-switch'));

  // The three latest blocked names, once recording is on.
  await t.ctl('settings-apply', 'LOG_BLOCKED=1');
  const blk = (n) => `Dec 07 12:04:${10 + n} unbound[4242:0] info: name${n}.example.net. always_nxdomain 127.0.0.1@41234 name${n}.example.net. A IN\n`;
  fs.appendFileSync(path.join(t.data, 'log/unbound.log'), [1, 2, 3, 4].map(blk).join(''));
  check('recently blocked: the three latest', await t.has('#recent-list', 'name4.example.net')
    && (await page.locator('#recent-list li').count()) === 3 && !(await t.text('#recent-list')).includes('name1.'), await t.text('#recent-list'));
  check('numbers: Blocked counts while recording', await t.is('#num-blocked', '4'), await t.text('#num-blocked'));
  await page.click('#recent .action-row');
  check('recently blocked: "See all" opens Activity', await t.is('h1', 'Activity') && await t.has('#blocked-list', 'name1.example.net'));
  await t.tab('home');
  await t.ctl('settings-apply', 'LOG_BLOCKED=0');
  check('recently blocked: gone with recording off', await t.until(() => document.getElementById('recent').hidden) && await t.is('#num-blocked', 'Off'));

  // Private DNS turned on in Android's settings meanwhile: with a server's name
  // (worse, as Android asks no other then), or on Automatic.
  const privateDns = 'Private DNS is on in Android\'s settings. It doesn\'t work together with this module: lookups can fail, or go around Unbound. Set it to Off.';
  t.setState('settings/private_dns_mode', 'hostname\n');
  check('private DNS: a warning', await t.has('#warnings .bad', privateDns), await t.text('#warnings'));
  check('private DNS: in the network\'s line', await line('Wi-Fi · Private DNS is on: set it to Off') && await page.isVisible('#net-dot.bad'), await t.text('#net-line'));
  await network();
  check('private DNS: on the network\'s page', await t.has('#net-notes .bad', privateDns), await t.text('#net-notes'));
  await t.tab('home');
  await t.ctl('redirect', 'off');
  check('private DNS: no matter with the redirect off', await status('Redirect off') && await t.until(() => !document.getElementById('warnings').textContent.includes('Private DNS')), await t.text('#warnings'));
  await t.ctl('redirect', 'on');
  t.setState('settings/private_dns_mode', 'opportunistic\n');
  check('private DNS on Automatic: a warning', await status('Protecting all DNS') && await t.has('#warnings .warn', privateDns), await t.text('#warnings'));
  check('private DNS on Automatic: in the network\'s line', await line('Wi-Fi · Private DNS is on: set it to Off') && await t.until(() => document.querySelector('#net-dot.warn')), await t.text('#net-line'));
  t.setState('settings/private_dns_mode', 'off\n');
  check('private DNS off again: nothing to say', await line('Wi-Fi · all good') && await t.until(() => !document.getElementById('warnings').textContent.includes('Private DNS')), await t.text('#warnings'));

  // Android crashed while Unbound had an exception for a local network: a
  // notice, whose button allows it again (lib/localnet.sh).
  fs.writeFileSync(path.join(t.data, 'localnet.off'), '2026-12-30 10:00: a crash (a test)\n');
  check('local network off: a notice', await t.has('#warnings', 'a DNS server or a blocklist at home cannot be reached'), await t.text('#warnings'));
  await t.shot('local-network-off');
  if (t.SHOTS) {
    await page.emulateMedia({ colorScheme: 'dark' });
    await t.shot('local-network-off-in-dark');
    await page.emulateMedia({ colorScheme: 'light' });
  }
  const button = await page.$('#warnings .btn');
  await t.until(() => new Promise((done) => setTimeout(() => done(true), 6000)));
  check('local network off: the button stays through a refresh', await button.evaluate((node) => node.isConnected));
  await button.click();
  check('local network off: allowed again', await t.until(() => !document.querySelector('#warnings .btn')) && !fs.existsSync(path.join(t.data, 'localnet.off')), await t.text('#warnings'));

  // The network: one line on Home, the details on its page.
  check('network: one line when all is well', await line('Wi-Fi · all good') && await page.isVisible('#net-dot.ok'), await t.text('#net-line'));
  check('network: what Unbound asks, on Home', (await t.text('#net-asks')).includes('Recursive'), await t.text('#net-asks'));
  await network();
  check('network page: what Unbound asks', await t.has('#net-kv', 'Unbound asks') && (await t.text('#net-kv')).includes('Recursive'), await t.text('#net-kv'));
  check('network page: recent events', (await page.locator('#net-events li').count()) > 0);
  check('network page: no encrypted check with Recursive', await page.isHidden('#net-check'));
  await t.shot('network');
  // An encrypted resolver on a network that cuts it by the server's name: the
  // check says so, and offers Hide server name.
  await t.ctl('settings-apply', 'RESOLVER=quad9');
  fs.mkdirSync(path.join(t.STATE, 'tls'), { recursive: true });
  t.setState('tls/dns.quad9.net', 'cut\n');
  await network();
  await page.click('#net-check-btn');
  check('check: says what cuts it', await t.has('#net-verdict', "by the server's name", 20000), await t.text('#net-verdict'));
  check('check: cut with the name', (await t.text('#net-checks')).includes("With the server's name: cut off"));
  check('check: works without it', (await t.text('#net-checks')).includes('Without the name: works'));
  check('check: the fix offered', await page.isVisible('#net-fix-btn'));
  check('check: says it contacts 1.1.1.1', (await t.text('#net-check')).includes('also contacts 1.1.1.1 (Cloudflare), to check the phone\'s clock'));
  await t.shot('network-check-sni', '#net-check');
  await page.click('#net-fix-btn');
  check('fix: works', await t.has('#net-verdict', 'gets through', 30000), await t.text('#net-verdict'));
  check('fix: Hide server name turned on', t.file('settings.conf').includes('HIDE_SNI=1'));
  check('fix: no longer offered', await page.isHidden('#net-fix-btn'));
  await t.tab('settings'); await page.click('a[href="#settings/dns"]');
  check('fix: Settings shows it', await t.until(() => document.querySelector('[name=HIDE_SNI]').checked) && await page.isHidden('#apply-bar'));
  await t.ctl('settings-apply', 'HIDE_SNI=0');
  // What the supervisor does by itself (lib/hidename.sh): hidden here, or it
  // did not help. The fix is not offered then.
  const hidename = (state) => fs.writeFileSync(path.join(t.data, 'run/hidename'), `100 ${state}\n`);
  hidename('on');
  await t.tab('home');
  check('hidden here: in the line', await line('Wi-Fi · server name hidden on this network') && await page.isVisible('#net-dot.ok'), await t.text('#net-line'));
  await network();
  await page.click('#net-check-btn');
  check('hidden here: explained', await t.has('#net-notes', 'so the name is hidden here') && await t.has('#net-verdict', 'the module hides the name here', 20000), await t.text('#net-notes'));
  check('hidden here: the fix not offered', await page.isHidden('#net-fix-btn'));
  check('hidden here: no name to remember it by, so nothing to forget', await page.isHidden('#net-forget-btn'));
  await t.shot('network-name-hidden');
  // Remembered by its name, which can be anything (hidename.known).
  t.setState('wifi-name', 'Office <b>"Wi-Fi"</b>\n');
  const known = path.join(t.data, 'hidename.known');
  const now = Math.floor(Date.now() / 1000);
  fs.writeFileSync(known, `${now}\twifi Office <b>"Wi-Fi"</b>\n${now}\twifi Library\n`);
  check('remembered: said', await t.has('#net-notes', 'The module remembers that, and hides the name from the start when you are back here.', 15000), await t.text('#net-notes'));
  check('remembered: can be forgotten', await page.isVisible('#net-forget-btn'));
  await t.shot('network-remembered', '[aria-label="Connection"]');
  await page.click('#net-forget-btn');
  check('forgotten: the name is sent again', await t.until(() => document.getElementById('net-forget').hidden) && !fs.existsSync(path.join(t.data, 'run/hidename')), await t.text('#net-notes'));
  check('forgotten: that one alone', fs.readFileSync(known, 'utf8') === `${now}\twifi Library\n`, fs.readFileSync(known, 'utf8'));
  fs.rmSync(known); t.dropState('wifi-name');
  hidename('blocked');
  await t.tab('home'); await network();
  check('did not help: a warning', await t.has('#net-notes .warn', "hiding the server's name did not help"), await t.text('#net-notes'));
  check('did not help: the fix not offered', await page.isHidden('#net-fix-btn'));
  await t.shot('network-blocks');
  fs.rmSync(path.join(t.data, 'run/hidename'), { force: true });
  t.dropState('tls');
  await t.ctl('settings-apply', 'RESOLVER=recursive');
  // A flood of forged replies made Unbound empty its cache.
  fs.writeFileSync(path.join(t.data, 'run/unwanted.last'), `${Math.floor(Date.now() / 1000) - 60}\n`);
  await network();
  check('poisoning attempt: explained', await t.has('#net-notes', 'emptied the cache') && (await t.text('#net-notes')).includes('poison'));
  await t.tab('home');
  check('poisoning attempt: in the line', (await t.text('#net-line')).includes('possible cache poisoning attempt'), await t.text('#net-line'));
  fs.rmSync(path.join(t.data, 'run/unwanted.last'));

  // Unbound runs but cannot resolve on this network (most lookups fail and so
  // does its probe): the redirect is held off, and Home says why until
  // Unbound resolves again.
  t.setState('probe', 'none\n');
  t.setState('ub.miss', '50\n');
  t.setState('ub.servfail', '50\n');
  check('held off: status', await status('Not blocking'), await t.text('#status-text'));
  check('held off shown in the status card', (await t.text('#status-sub')).includes('cannot resolve names on this network'));
  check('held off: red dot', await page.isVisible('#status-dot.bad'));
  await t.shot('cannot-resolve');
  // The switch to the network's servers is tried while nothing is blocked yet.
  t.statusPatch = { network_dns: '10.0.2.3' };
  const reads = () => t.executed.filter((command) => /ctl\.sh '?status'?$/.test(command)).length;
  const readBefore = reads();   // the second one from here on starts once the first is drawn
  for (let i = 0; i < 100 && reads() < readBefore + 3; i++) await page.waitForTimeout(100);
  check('held off: until the switch has worked', (await t.text('#status-text')) === 'Not blocking', await t.text('#status-text'));
  t.statusPatch = null;
  // The network's DNS servers appear (the supervisor looks within a pass):
  // Unbound forwards to them and keeps blocking.
  t.setState('dns-servers', ' /10.0.2.3 ');
  check('network DNS fallback: status', await status('Network DNS fallback'), await t.text('#status-text'));
  check('network DNS fallback: amber dot', await page.isVisible('#status-dot.warn'));
  // Its text follows a moment after it.
  check('network DNS fallback: says blocking still works', await t.until(() => document.getElementById('status-sub').textContent.includes('Blocking still works')), await t.text('#status-sub'));
  check('network: the fallback in its line', await t.until(() => document.getElementById('net-line').textContent.startsWith("Wi-Fi · network's DNS"), null, 25000)
    && await page.isVisible('#net-dot.warn'), await t.text('#net-line'));
  await t.shot('network-dns-fallback');
  // Unbound resolves again; leaving that network is looked at at once.
  t.setState('probe', '3\n');
  t.dropState('dns-servers');
  check('protecting again once Unbound resolves', await t.protecting(20000));

  // The network's line follows the status at once, not at its own slower
  // poll: Unbound stopping and starting (a hot install's takeover).
  await line('Wi-Fi · all good');
  await t.ctl('stop');
  check('stopped: status', await status('Not running', 15000));
  check('network: follows Unbound stopping', await lineEnds('Unbound is not running'), await t.text('#net-line'));
  await t.ctl('start');
  await t.protecting(20000);
  check('network: follows Unbound starting', await line('Wi-Fi · all good', 6000), await t.text('#net-line'));

  // Falling back off and Unbound down: the redirect stays, so Home says DNS
  // is blocked (not that apps use the network's DNS). On a kernel without
  // IPv6 NAT (the fake's ip6tables.nonat, from a fresh start) the module
  // rejects IPv6 DNS instead: run/redirect.v6 says "blocked", written by the
  // module, and the IPv6 tile shows it.
  await t.ctl('stop');
  await status('Not running', 15000);
  t.setState('ip6tables.nonat', '');
  await t.ctl('start');
  await t.protecting(20000);
  await t.ctl('settings-apply', 'NETWORK_FALLBACK=0');
  t.setState('start-fails', '1000\n');
  killUnbound();
  check('fail closed: status says DNS is blocked', await status('DNS blocked'), await t.text('#status-text'));
  check('fail closed: sub text', (await t.text('#status-sub')).includes("falling back to the network's DNS is off"), await t.text('#status-sub'));
  check('fail closed: red dot', await page.isVisible('#status-dot.bad'));
  check('fail closed: a notice says why IPv6 DNS is blocked', await t.has('#warnings', 'so IPv6 DNS is blocked'), await t.text('#warnings'));
  check('fail closed: the network\'s line says DNS is blocked', await lineEnds('DNS blocked: Unbound is not running'), await t.text('#net-line'));
  await t.shot('dns-blocked');
  if (t.SHOTS) {
    await page.emulateMedia({ colorScheme: 'dark' });
    await t.shot('dns-blocked-in-dark');
    await page.emulateMedia({ colorScheme: 'light' });
  }
  await network();
  check('fail closed: This network says DNS is blocked', await t.has('#net-kv', 'DNS is blocked until Unbound runs'), await t.text('#net-kv'));
  await t.tab('home'); await page.click('.nums a >> nth=0');
  check('fail closed: IPv6 tile reads Blocked', await t.until(() => /IPv6 DNS\s*Blocked/.test(document.getElementById('stats').textContent)),
    `${await t.text('#stats')} ${t.file('run/redirect.v6')}`);
  await t.tab('home');
  // A start with falling back still off: the redirect is there before Unbound
  // answers, so lookups fail meanwhile. Not "Protecting".
  t.dropState('start-fails');
  t.setState('start-delay', '10\n');
  await t.ctl('restart');
  check('fail closed: a start says so, not "Protecting all DNS"', await status('Starting', 8000), await t.text('#status-text'));
  check('fail closed: a start: lookups fail until it answers', (await t.text('#status-sub')).includes('lookups fail until it answers'), await t.text('#status-sub'));
  check('fail closed: a start: the network\'s line', await lineEnds('DNS blocked: Unbound is starting'), await t.text('#net-line'));
  check('fail closed: protecting once Unbound answers', await t.protecting(30000));
  t.dropState('start-delay');
  await t.ctl('settings-apply', 'NETWORK_FALLBACK=1');
  t.dropState('ip6tables.nonat');
  // Home already says "Protecting all DNS": wait for the restarted Unbound
  // itself (a new pid), then for Home.
  const pid = () => t.file('run/unbound.pid').trim();
  const before = pid();
  await t.ctl('restart');
  for (let n = 0; n < 400 && ['', before].includes(pid()); n++) await page.waitForTimeout(100);
  check('fail closed: protecting again after restoring', await t.protecting() && !['', before].includes(pid()), pid());

  // Falling back on, Unbound down and its redirect still there (until the
  // supervisor's next pass, or left by a supervisor that died): Home says what
  // it always did, not that DNS is blocked.
  t.setState('start-fails', '1000\n');
  killUnbound();
  t.statusPatch = { redirect_active: true };
  check('falling back on, redirect left: not "DNS blocked"', await status('Starting… / not running'), await t.text('#status-text'));
  check('falling back on, redirect left: apps use the network\'s DNS', (await t.text('#status-sub')).includes('Apps use the network\'s DNS while Unbound is down.'), await t.text('#status-sub'));
  await network();
  check('falling back on, redirect left: This network as before', await t.has('#net-kv', 'nothing: Unbound is not running'), await t.text('#net-kv'));
  t.statusPatch = null;
  t.dropState('start-fails');
  await t.ctl('restart');
  await t.tab('home');
  check('falling back on: protecting again', await t.protecting());
});
