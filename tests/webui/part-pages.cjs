// Every page with something on it: nothing under the floating bar, nothing
// wider than the screen, every setting once; with --screenshots, a picture.
'use strict';

const fs = require('fs');
const path = require('path');

require('./harness.cjs')(async (t) => {
  const { page, check } = t;
  const url = (n) => `https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/${n}.txt`;
  await t.ctl('list-add', url('pro'), 'HaGeZi Pro');
  await t.ctl('list-add', 'https://lists.example.org/a-rather-long-address/that-goes-on/and-on/for-a-while/list.txt', 'A list with quite a long name of its own');
  await t.ctl('update-lists', '--force');
  await t.ctl('allow-add', 'static.example.com');
  await t.ctl('block-add', 'annoying.example.org');
  await t.ctl('app-add', 'com.bank.app');
  await t.ctl('settings-apply', 'LOG_BLOCKED=1', 'RESOLVER=custom',
    'FORWARDERS=45.90.28.0#abc123.dns.nextdns.io,2a07:a8c0::#abc123.dns.nextdns.io,9.9.9.11#dns11.quad9.net,1.1.1.1#one.one.one.one');
  await t.ctl('backup-save');
  const blk = (time, zone, name) => `Dec 07 ${time} unbound[4242:0] info: ${zone}. always_nxdomain 127.0.0.1@41234 ${name}. A IN\n`;
  fs.appendFileSync(path.join(t.data, 'log/unbound.log'), ['app-measurement.com', 'g.doubleclick.net', 'graph.facebook.com', 'metrics.icloud.com',
    'a-very-long-host-name-for-telemetry.eu-central-1.elasticbeanstalk.example.com'].flatMap((n, i) => Array(i + 1).fill(blk(`12:0${i}:31`, i % 2 ? n.split('.').slice(-2).join('.') : n, n))).join(''));

  await t.open();
  await t.protecting();
  // Its three lookups' numbers fit, also when they are large.
  t.statusPatch = { queries: 1234567, cache_hits: 876543, blocked_lookups: 98765, stats_since: 1765000000 };
  await t.is('#num-queries', '1.2M');
  await t.has('#recent-list', 'app-measurement.com');
  await page.waitForFunction(() => document.getElementById('net-line').textContent.includes('·'));
  const pages = await page.$$eval('.page', (ss) => ss.map((s) => s.dataset.page));
  pages.push('activity/numbers', 'activity/log');
  const sizes = [[390, 844, 100], [320, 640, 100], [390, 844, 130]];
  for (const p of pages) {
    await t.open(p);
    await t.idle();
    if (p === 'settings/backup') { await page.click('#backups li button'); await t.idle(); }
    if (p === 'blocking') await page.click('#sources .item-open >> nth=1');
    if (p === 'settings/dns') await page.click('#servers .item-open >> nth=1');
    if (t.SHOTS) {
      await page.waitForTimeout(400);
      const h = await page.evaluate(() => document.documentElement.scrollHeight);
      await t.shot(`page-${p.replace('/', '-')}`);
      if (h > 844) await page.evaluate(() => scrollTo(0, 99999)).then(() => t.shot(`page-${p.replace('/', '-')}-end`));
    }
    for (const [width, height, zoom] of sizes) {
      await page.setViewportSize({ width, height });
      await page.evaluate((z) => { document.body.style.zoom = z / 100; }, zoom);
      const r = await page.evaluate(async () => {
        scrollTo(0, 99999);
        await new Promise((f) => requestAnimationFrame(() => requestAnimationFrame(f)));
        const shown = [...document.querySelectorAll('.page:not([hidden]) :is(a, button, input, select, textarea, pre, p, li)')]
          .filter((e) => e.offsetParent !== null);
        const box = (e) => e.getBoundingClientRect();
        const wide = shown.find((e) => box(e).right > innerWidth + 1 || box(e).left < -1);
        const last = Math.max(...shown.map((e) => box(e).bottom));
        return { over: document.documentElement.scrollWidth > innerWidth, wide: wide && (wide.id || wide.className || wide.textContent.slice(0, 40)),
          gap: Math.round(box(document.getElementById('tabs')).top - last), bar: box(document.getElementById('tabs')).width };
      });
      check(`${p}: ${width} px at ${zoom} %: nothing too wide`, !r.over && !r.wide, JSON.stringify(r));
      check(`${p}: ${width} px at ${zoom} %: its end clears the bar`, r.gap >= 8, JSON.stringify(r));
    }
    await page.setViewportSize({ width: 390, height: 844 });
  }
  // The same with the Apply bar above the tabs.
  await t.open('settings/cache');
  await page.waitForSelector('#settings-form:not(.loading)');
  await page.selectOption('[name=THREADS]', '2');
  await page.waitForTimeout(400); // it slides in
  const apply = await page.evaluate(() => {
    scrollTo(0, 99999);
    const last = [...document.querySelectorAll('.page:not([hidden]) :is(input, select)')].pop().getBoundingClientRect();
    const bar = document.getElementById('apply-bar').getBoundingClientRect();
    return [bar.top - last.bottom, document.getElementById('tabs').getBoundingClientRect().top - bar.bottom];
  });
  check('the Apply bar: between the last control and the tabs', apply[0] >= 8 && apply[1] >= 8, JSON.stringify(apply));

  // All is well: Home fits on one screen.
  await t.open();
  await t.has('#recent-list', 'app-measurement.com');
  const room = await page.evaluate(() => {
    const end = Math.max(...[...document.querySelectorAll('[data-page=home] > *')].filter((e) => e.offsetParent).map((e) => e.getBoundingClientRect().bottom));
    return document.getElementById('tabs').getBoundingClientRect().top - end;
  });
  check('Home fits on one screen', room >= 0, String(room));

  // Each setting has exactly one control. LOG_BLOCKED's has an id.
  const keys = Object.keys(JSON.parse((await t.ctl('settings')).stdout).settings);
  const controls = await page.evaluate((ks) => ks.map((k) => {
    const c = [...document.querySelectorAll(k === 'LOG_BLOCKED' ? '#blocked-switch' : `[name="${k}"]`)];
    return `${k}:${c.length && c.every((e) => e.type === 'radio') ? 1 : c.length}`;
  }), keys);
  check('each setting has exactly one control', keys.length >= 21 && controls.every((c) => c.endsWith(':1')), controls.join(' '));
  // A short text and its full one: "More" swaps them, in place.
  await t.open('settings/networks');
  const sub = page.locator('label.toggle:has([name=NETWORK_FALLBACK]) .sub');
  await page.waitForSelector('#settings-form:not(.loading)');
  check('texts: short at first', (await sub.innerText()).replace(/\s+/g, ' ').trim() === 'When Unbound cannot resolve names on a network. More', await sub.innerText());
  await sub.locator('.more').click();
  check('texts: in full after "More"', (await sub.innerText()).includes('Off: DNS fails instead, also while Unbound is not running.')
    && (await sub.innerText()).endsWith('Less'), await sub.innerText());
  check('texts: "More" does not flip the switch', await page.isChecked('[name=NETWORK_FALLBACK]') && await page.isHidden('#apply-bar'));
});
