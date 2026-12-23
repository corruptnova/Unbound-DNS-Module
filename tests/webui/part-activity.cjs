// Activity: recording and the blocked names, Allow, the numbers, the logs.
'use strict';

const fs = require('fs');
const path = require('path');

require('./harness.cjs')(async (t) => {
  const { page, check } = t;
  const settings = () => t.file('settings.conf');
  const rows = () => t.text('#blocked-list');
  const part = (p) => page.click(`.page a.seg[href="#${p}"]`);

  // --- numbers ----------------------------------------------------------------
  await page.click('.nums a >> nth=0');
  await t.has('#stats', 'Queries');
  check('ipv6 status shown', /IPv6 DNS\s*Redirected/.test(await t.text('#stats')), await t.text('#stats'));
  check('counting since shown', (await t.text('#stats-since')).startsWith('Counted since'));
  t.setState('ub.queries', '7\n');
  const reset = page.locator('button[aria-label="Reset statistics"]');
  await reset.click();
  check('stats reset asks first', (await reset.textContent()) === 'Tap again to reset');
  await reset.click();
  check('stats reset', await t.toast('Statistics reset'));
  check('stats reset to zero', await t.until(() => /Queries\s*0/.test(document.getElementById('stats').textContent)));
  // The DNS cache tile shows the size now and the limit; clearing it empties it.
  t.setState('ub.cached', '2000\n');
  check('cached answers shown', await t.until(() => /Cached answers\s*2,000/.test(document.getElementById('stats').textContent)));
  check('cache size and limit shown', /DNS cache\s*2\.1 of 24 MB/.test(await t.text('#stats')), await t.text('#stats'));
  await t.shot('numbers');
  await page.click('#cache-btn');
  check('cache cleared', await t.toast('DNS cache cleared') && await t.until(() => /Cached answers\s*0/.test(document.getElementById('stats').textContent)));
  check('cache cleared from the WebUI', fs.readFileSync(path.join(t.STATE, 'ub.cached'), 'utf8').trim() === '0');
  // The Blocked tile with recording off: a link that says to turn it on.
  check('blocked tile: asks to turn recording on', (await t.text('#blocked-tile')) === 'Turn on recording', await t.text('#stats'));
  await page.click('#blocked-tile');

  // --- blocked ----------------------------------------------------------------
  check('blocked: blurb', (await t.text('#part-blocked')).includes(
    "Off by default. While on, every blocked lookup is written to the phone's storage: a little more wear and battery, and a record of the blocked names this phone and devices on its hotspot looked up, kept until you clear it. It can't tell which app or device asked."));
  check('blocked: off message', await t.is('#blocked-empty', 'Recording is off.'), await t.text('#blocked-empty'));
  check('blocked: switch off at first', !(await page.isChecked('#blocked-switch')));
  await t.shot('blocked-off');
  await t.clearToast();
  t.setState('set-option-fails', '');
  await page.click('.switch:has(#blocked-switch)');
  // Unbound refuses the change: the switch is saved but not applied.
  check('blocked: saved-only toast', await t.toast('Saved; used when Unbound starts'), await t.text('#toast'));
  t.dropState('set-option-fails');
  check('blocked: nothing yet', await t.is('#blocked-empty', 'Nothing blocked yet.'), await t.text('#blocked-empty'));
  check('blocked: recording on', settings().includes('LOG_BLOCKED=1') && await page.isChecked('#blocked-switch'), settings());
  const blk = (time, zone, name) => `Dec 07 ${time} unbound[4242:0] info: ${zone}. always_nxdomain 127.0.0.1@41234 ${name}. A IN\n`;
  const log = (...l) => fs.appendFileSync(path.join(t.data, 'log/unbound.log'), l.join(''));
  log(blk('12:04:29', 'ads.example.com', 'ads.example.com'), blk('12:04:30', 'ads.example.com', 'ads.example.com'),
    blk('12:04:31', 'tracker.net', 'x.tracker.net'));
  await t.has('#blocked-list', 'x.tracker.net');
  check('blocked: newest first', (await rows()).indexOf('x.tracker.net') >= 0 && (await rows()).indexOf('x.tracker.net') < (await rows()).indexOf('ads.example.com'), await rows());
  check('blocked: caught by zone', (await rows()).includes('caught by tracker.net') && !(await rows()).includes('caught by ads.example.com'), await rows());
  check('blocked: count', (await rows()).includes('×2'), await rows());
  check('blocked: summary', (await t.text('#blocked-summary')).startsWith('3 blocked since'), await t.text('#blocked-summary'));
  await t.shot('blocked-list');
  // The Blocked tile shows the same total, and opens this again.
  await part('activity/numbers');
  check('blocked tile: the total', await t.is('#blocked-tile-count', '3') && (await t.text('#blocked-tile')).includes('since'), await t.text('#stats'));
  await page.click('#blocked-tile');
  check('blocked tile: opens the names', await page.isVisible('#blocked-list'));

  // --- Allow ------------------------------------------------------------------
  const allowed = () => t.file('lists/allow.list').trim();
  const button = (name) => page.locator(`#blocked-list button[aria-label="Allow ${name}"]`);
  const reads = (name, text, timeout) => t.until(([n, x]) => [...document.querySelectorAll('#blocked-list li')]
    .some((l) => l.querySelector('.item-title').textContent === n && l.lastChild.textContent === x), [name, text], timeout);
  const nx = (name) => fs.readFileSync(path.join(t.data, 'blocklist.conf'), 'utf8').split('\n').some((l) => l.includes(`"${name}`));
  // Another tab's own block of the same name: "Never block" wins over it.
  await t.ctl('block-add', 'ads.example.com');
  check('allow: the name was blocked', nx('ads.example.com'));
  await t.tab('home'); await t.tab('activity');
  await button('ads.example.com').click();
  check('allow: says so', await t.toast('ads.example.com will not be blocked'), await t.text('#toast'));
  check('allow: the button reads "Allowed"', await reads('ads.example.com', 'Allowed'), await rows());
  check('allow: in Never block, unblocked', allowed() === 'ads.example.com' && !nx('ads.example.com'), allowed());
  await t.shot('allowed');
  await button('ads.example.com').click();
  check('allow: another tap takes it back', await reads('ads.example.com', 'Allow') && allowed() === '' && nx('ads.example.com'), allowed());
  // Several in a row: none is lost.
  await button('ads.example.com').click(); await button('x.tracker.net').click();
  check('allow: two in a row', await reads('ads.example.com', 'Allowed') && await reads('x.tracker.net', 'Allowed')
    && allowed().split('\n').sort().join() === 'ads.example.com,x.tracker.net', allowed());
  await button('ads.example.com').click(); await button('x.tracker.net').click();
  await reads('x.tracker.net', 'Allow');
  // A name as an app spelled it, a parent allowed, and an own block between.
  await t.ctl('allow-add', 'tracker.net');
  await t.ctl('block-add', 'own.tracker.net');
  log(blk('12:05:00', 'own.tracker.net', 'a.own.tracker.net'), blk('12:05:01', 'tracker.net', 'X.Tracker.net'));
  await t.tab('home'); await t.tab('activity');
  check('allow: allowed by a parent: no button', await reads('x.tracker.net', 'Allowed') && (await button('x.tracker.net').count()) === 0, await rows());
  check('allow: capitals: the same name', await reads('X.Tracker.net', 'Allowed') && (await button('X.Tracker.net').count()) === 0, await rows());
  check('allow: an own block under an allowed parent: can be allowed', await reads('a.own.tracker.net', 'Allow') && (await button('a.own.tracker.net').count()) === 1, await rows());
  await button('a.own.tracker.net').click();
  check('allow: and is', await reads('a.own.tracker.net', 'Allowed') && allowed().includes('a.own.tracker.net'), allowed());
  // As merge.awk decides it.
  const st = await page.evaluate(() => [['a.b.c', ['b.c'], []], ['a.b.c', ['c'], ['b.c']], ['a.b.c', ['a.b.c'], ['a.b.c']],
    ['A.b.C', ['a.b.c'], []], ['a.b.c', ['b.c'], ['b.c']], ['xb.c', ['b.c'], []], ['a.b.c', [], []]].map((x) => allowState(...x)).join());
  check('allow: closest entry decides', st === 'parent,,own,own,parent,,', st);
  for (const d of ['tracker.net', 'a.own.tracker.net']) await t.ctl('allow-remove', d);
  for (const d of ['own.tracker.net', 'ads.example.com']) await t.ctl('block-remove', d);

  const clr = page.locator('button[aria-label="Clear"]');
  await clr.click();
  check('blocked: clear asks first', (await clr.textContent()) === 'Tap again to clear');
  await clr.click();
  check('blocked: cleared', await t.until(() => document.getElementById('blocked-list').children.length === 0) && (await t.text('#blocked-empty')) === 'Nothing blocked yet.');
  await page.click('.switch:has(#blocked-switch)');
  check('blocked: recording off', await t.is('#blocked-empty', 'Recording is off.') && !settings().includes('LOG_BLOCKED'), settings());

  // --- logs -------------------------------------------------------------------
  await part('activity/log');
  check('log shows module log', await t.has('#log', 'redirect: on'), (await t.text('#log')).slice(0, 200));
  await page.click('[data-log="unbound"]');
  check('log: Unbound\'s own', await t.hasNot('#log', 'redirect: on') && (await page.getAttribute('[data-log="unbound"]', 'aria-selected')) === 'true');
  await page.click('[data-log="diag"]');
  check('diagnostics shown', await t.has('#log', 'Unbound DNS module diagnostics') && (await page.textContent('#log')).includes('== redirect rules'));
  await t.shot('log');
  await page.click('#log-copy');
  check('log: copied or selected', await t.until(() => ['Copied', 'Selected; long-press to copy'].includes(document.getElementById('toast').textContent)));
});
