// Settings: what each page changes, the server list and its text form,
// custom.conf, the trust anchor, the defaults.
'use strict';


require('./harness.cjs')(async (t) => {
  const { page, check } = t;
  const conf = () => t.file('settings.conf');
  const pid = () => t.file('run/unbound.pid').trim();
  const open = async (p) => { await t.tab('settings'); await page.click(`.page a[href="#settings/${p}"]`); await page.waitForSelector('#settings-form:not(.loading)'); };
  const flip = (k) => page.click(`.switch:has([name=${k}])`);
  const watchBusy = () => page.evaluate(() => {
    const b = document.getElementById('busy-text');
    window.busyTexts = [];
    if (!window.busyWatch) (window.busyWatch = new MutationObserver(() => window.busyTexts.push(b.textContent))).observe(b, { childList: true, characterData: true, subtree: true });
  });
  const apply = async () => { await t.clearToast(); await page.click('#apply-btn'); return t.toast('Applied'); };
  const error = (text, timeout = 40000) => t.has('#apply-error:not([hidden])', text, timeout);
  await watchBusy();

  // --- the list, About ------------------------------------------------------------
  await t.tab('settings');
  await page.waitForSelector('#settings-form:not(.loading)');
  check('list: the resolver', (await t.text('#line-dns')) === 'Recursive', await t.text('#line-dns'));
  check('list: privacy', (await t.text('#line-privacy')) === 'DNSSEC on · rebinding protection off', await t.text('#line-privacy'));
  check('list: networks', (await t.text('#line-networks')) === 'IPv6 on · local names on · fallback on', await t.text('#line-networks'));
  check('list: cache', (await t.text('#line-cache')) === 'Medium cache, kept across restarts', await t.text('#line-cache'));
  check('list: versions', await t.has('#line-about', 'v1.26.2-r1 · Unbound 1.26.2'), await t.text('#line-about'));
  check('version shown', (await page.click('a[href="#settings/about"]'), await t.text('#unbound-version')) === '1.26.2' && (await t.text('#module-version')) === 'v1.26.2-r1');

  // --- a resolver -------------------------------------------------------------------
  await open('dns');
  check('settings page loads current resolver', (await page.inputValue('input[name=RESOLVER]:checked')) === 'recursive');
  check('apply bar hidden without changes', await page.isHidden('#apply-bar'));
  check('hide server name off by default', !(await page.isChecked('input[name=HIDE_SNI]')));
  check('hide server name unavailable with recursive', await page.isDisabled('input[name=HIDE_SNI]'));
  await page.check('input[name=RESOLVER][value=quad9]');
  check('apply bar appears on change', await page.isVisible('#apply-bar') && (await t.text('#apply-summary')) === '1 unsaved change');
  check('hide server name available with an encrypted resolver', await page.isEnabled('input[name=HIDE_SNI]'));
  // Settings apply with a reload: Unbound keeps running, and its cache.
  let before = pid();
  check('quad9 applied', await apply() && conf().includes('RESOLVER=quad9'));
  check('quad9 rendered', t.file('options.conf').includes('9.9.9.9@853#dns.quad9.net'));
  check('applies without restarting Unbound', pid() === before);
  check('says applying', (await page.evaluate(() => window.busyTexts)).includes('Applying…'));

  // --- only the module reads these: saved without touching Unbound ----------------------
  for (const [key, p, what] of [['NOTIFY', null, 'notifications'], ['CACHE_KEEP', 'cache', 'keep the cache'],
    ['LOCAL_NAMES', 'networks', 'local names'], ['NETWORK_FALLBACK', 'networks', 'falling back']]) {
    if (p) await open(p); else await t.tab('settings');
    check(`${what}: on by default`, await page.isChecked(`input[name=${key}]`));
    before = pid();
    await watchBusy();
    await flip(key);
    check(`${what}: turned off`, await apply() && conf().includes(`${key}=0`), conf());
    check(`${what}: says saving, not applying`, (await page.evaluate(() => window.busyTexts)).join() === 'Saving…', await page.evaluate(() => window.busyTexts.join()));
    check(`${what}: Unbound untouched`, pid() === before);
    await flip(key);
    check(`${what}: back on`, await apply() && !conf().includes(`${key}=`), conf());
  }
  const local = await t.text('label.toggle:has(input[name=LOCAL_NAMES])');
  check('local names switch labelled', local.includes('Ask the network for local names'));
  check('local names blurb', local.includes("Names like printer.lan or nas.home.arpa go to your Wi-Fi's own DNS server, as they would without this module. Only names that can't exist on the internet."));
  check('the fall-back switch says DNS fails while Unbound is down', (await t.text('[data-page="settings/networks"]')).includes('Off: DNS fails instead, also while Unbound is not running.'));

  // --- your servers ----------------------------------------------------------------------
  const servers = () => page.locator('#servers li');
  const box = (label) => page.locator(`#servers input[aria-label^="${label}"]`);
  await open('dns');
  await page.check('input[name=RESOLVER][value=custom]');
  check('servers: a list, empty', await page.isVisible('#server-add') && (await servers().count()) === 0 && await page.isHidden('#forwarders'));
  await page.click('#server-add');
  await box('Address').fill('1.2.3.4');
  check('servers: named by its address', (await t.text('#servers')).startsWith('1.2.3.4No name yet'), await t.text('#servers'));
  await page.click('#apply-btn');
  check('server without TLS name rejected', await error('invalid server'), await t.text('#apply-error'));
  await t.shot('settings-error', '#apply-error');
  check('rejected change not saved', conf().includes('RESOLVER=quad9'));
  check('rejected change: still there to correct', await page.isChecked('input[name=RESOLVER][value=custom]') && (await t.text('#servers')).includes('1.2.3.4') && await page.isVisible('#apply-bar'));
  if (!(await box('TLS').count())) await page.click('#servers .item-open');
  await box('Address').fill('9.9.9.9'); await box('TLS').fill('dns.quad9.net');
  await page.click('#server-add');
  check('servers: the new one opens, the other closes', (await box('Address').count()) === 1 && (await box('Address').inputValue()) === '');
  await box('Address').fill(' 2620:fe::fe '); await box('TLS').fill('dns.quad9.net');
  await page.click('#server-add');   // left empty: not counted
  check('custom servers stored', await apply() && t.file('forwarders.list') === '9.9.9.9#dns.quad9.net\n2620:fe::fe#dns.quad9.net\n', `${t.file('forwarders.list')} ${await t.text('#apply-error')}`);
  check('servers: shown as stored', (await servers().count()) === 2, await t.text('#servers'));
  await page.click('#servers-mode');
  check('servers as text', (await page.inputValue('#forwarders')) === '9.9.9.9 dns.quad9.net\n2620:fe::fe dns.quad9.net' && await page.isHidden('#servers-list'), await page.inputValue('#forwarders'));
  check('servers as text: no change yet', await page.isHidden('#apply-bar'));
  await page.fill('#forwarders', '9.9.9.9 dns.quad9.net\n2620:fe::fe dns.quad9.net\n1.1.1.1@853 one.one.one.one\n');
  check('servers as text: counts as a change', await page.isVisible('#apply-bar'));
  await page.click('#servers-mode');
  check('servers: the list takes the text over', (await servers().count()) === 3 && (await t.text('#servers')).includes('1.1.1.1@853one.one.one.one') && await page.isVisible('#apply-bar'), await t.text('#servers'));
  await page.click('#servers .item-open >> nth=0');
  await page.click('#servers li:first-child button:has-text("Remove")');
  check('servers: one removed', await apply() && t.file('forwarders.list') === '2620:fe::fe#dns.quad9.net\n1.1.1.1@853#one.one.one.one\n', t.file('forwarders.list'));
  await page.click('#back-link');
  check('list: counts the servers', (await t.text('#line-dns')) === 'Custom · 2 servers', await t.text('#line-dns'));

  // --- DNSSEC, Discard ----------------------------------------------------------------------
  await open('privacy');
  await flip('DNSSEC');
  check('dnssec-off warning shown', await page.isVisible('#dnssec-off-warning'));
  check('permissive disabled without validation', await page.isDisabled('input[name=DNSSEC_PERMISSIVE]'));
  await page.click('#discard-btn');
  check('discard restores the form', await page.isChecked('input[name=DNSSEC]') && await page.isHidden('#apply-bar'));
  // Rebind protection's exceptions: only asked for while it is on.
  const allow = '[name=REBIND_ALLOW]';
  check('rebind exceptions: hidden while it is off', await page.isHidden(allow));
  await flip('REBIND_PROTECT');
  await page.fill(allow, 'NAS.Example.com.\n\n *.plex.direct \nnas.example.com\nnope\n');
  check('rebind exceptions: one change with the switch, one for them', (await t.text('#apply-summary')) === '2 unsaved changes', await t.text('#apply-summary'));
  await t.shot('settings-rebind', '#rebind-allow');
  await page.click('#apply-btn');
  check('rebind exceptions: what is no domain is refused by name', await error('not a domain: nope'), await t.text('#apply-error'));
  check('rebind exceptions: nothing saved, all still there', !conf().includes('REBIND') && (await page.inputValue(allow)).includes('nope'), conf());
  await page.fill(allow, 'NAS.Example.com.\n\n *.plex.direct \nnas.example.com\n');
  check('rebind exceptions: saved', await apply() && conf().includes('REBIND_ALLOW=nas.example.com,plex.direct') && conf().includes('REBIND_PROTECT=1'), conf());
  check('rebind exceptions: nothing left to apply, one per line', await page.isHidden('#apply-bar') && (await page.inputValue(allow)) === 'nas.example.com\nplex.direct', await page.inputValue(allow));
  await page.fill(allow, 'nas.example.com\nplex.direct\n');
  await page.evaluate(() => live.settings.refresh());
  check('rebind exceptions: a new line begun is left alone', (await page.inputValue(allow)).endsWith('direct\n') && await page.isHidden('#apply-bar'));
  check('rebind exceptions: for Unbound', t.file('options.conf').includes('private-domain: "plex.direct"'));
  await page.click('#back-link');
  check('list: counts the exceptions', (await t.text('#line-privacy')) === 'DNSSEC on · rebinding protection on, 2 exceptions', await t.text('#line-privacy'));
  await open('privacy');
  await page.fill(allow, '');
  await flip('REBIND_PROTECT');
  check('rebind exceptions: gone', await apply() && !conf().includes('REBIND'), conf());
  await t.clearToast();
  await page.click('#anchor-update');
  check('trust anchor check', await t.has('#toast', 'up to date', 20000), await t.text('#toast'));
  check('anchor keys listed', (await t.text('#anchor-status')).includes('20326'));

  // --- custom.conf -----------------------------------------------------------------------------
  await open('advanced');
  await t.until(() => document.getElementById('custom-conf').value.includes('Your own Unbound settings'));
  const customBefore = t.file('custom.conf');
  t.slow = 'custom-get';
  await page.fill('#custom-conf', 'server:\n    BROKEN: yes\n');
  await page.click('#custom-save');
  check('broken custom.conf rolled back', await error('previous settings are back'), await t.text('#apply-error'));
  check('custom.conf file restored', t.file('custom.conf') === customBefore);
  // The restored file is already in the editor when the overlay goes away: a
  // draft typed right after is not overwritten by a late re-read.
  await page.waitForSelector('#busy', { state: 'hidden' });
  check('rolled-back custom.conf shown in the editor', (await page.inputValue('#custom-conf')).trim() === customBefore.trim());
  // A desktop guide's settings that undo the sandbox: refused, file untouched,
  // and the draft stays in the editor to be corrected.
  const draft = 'server:\n    username: ""\n    chroot: ""\n';
  await page.fill('#custom-conf', draft);
  await page.waitForTimeout(3000);
  check('draft typed after a rollback survives', (await page.inputValue('#custom-conf')) === draft);
  await page.click('#custom-save');
  check('sandbox options refused', await error('may not set') && (await t.text('#apply-error')).includes('username, chroot'), await t.text('#apply-error'));
  check('refused custom.conf not written', t.file('custom.conf') === customBefore);
  check('refused draft kept in the editor', (await page.inputValue('#custom-conf')) === draft);
  await t.shot('custom-refused', '#apply-error');
  await t.tab('home'); await open('advanced'); await page.waitForTimeout(2500);
  check('a draft survives a look at another tab', (await page.inputValue('#custom-conf')) === draft);
  check('an error does not follow to another page', await page.isHidden('#apply-error'));
  t.slow = null;

  // --- defaults: also for what is not applied yet --------------------------------------------------
  await page.selectOption('[name=LOG_LEVEL]', '2');
  const restore = page.locator('button[aria-label="Restore all defaults"]');
  await restore.click();
  check('restore asks first', (await restore.textContent()) === 'Tap again to restore');
  await t.clearToast();
  await restore.click();
  check('defaults restored', await t.has('#toast', 'defaults') && !conf().includes('RESOLVER='), conf());
  check('defaults: nothing left to apply', await page.isHidden('#apply-bar') && (await page.inputValue('[name=LOG_LEVEL]')) === '1');
});
