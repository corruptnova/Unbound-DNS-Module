// Blocking > Apps without blocking. Light: the manager knows the apps' names;
// dark: it does not.
'use strict';

const fs = require('fs');
const path = require('path');

require('./harness.cjs')(async (t) => {
  const { page, check, data, tmp } = t;
  const named = t.scheme === 'light';
  const list = () => t.file('lists/apps.list').trim();
  const rows = async () => (await page.locator('#apps-list li').allTextContents()).map((x) => x.replace(/\s+/g, ' ').trim());
  const sw = (pkg) => page.locator(`#apps-list li:has-text("${pkg}") input`);
  const tap = (pkg) => page.click(`#apps-list li:has-text("${pkg}") .switch`);
  const open = async () => { await t.open('blocking/apps'); await page.waitForSelector('#apps-list li'); };

  await t.tab('blocking');
  check('apps: none in Blocking', await t.until(() => /^None/.test(document.getElementById('apps-count').textContent)), await t.text('#apps-count'));
  await page.click('#apps-count');
  await page.waitForSelector('#apps-list li');
  check('apps: yours, not Android\'s own', (await rows()).join('|')
    === (named ? 'Fun <b>Game</b>com.game.fun|My Bankcom.bank.app' : 'com.bank.app|com.game.fun'), (await rows()).join('|'));
  const text = await t.text('[data-page="blocking/apps"]');
  check('apps: says they still use Unbound', text.includes('Their lookups still go through Unbound'));
  check('apps: says answers are shared', text.includes('Android shares answers between apps'));
  check('apps: no Android version note', await page.isHidden('#apps-old'));
  await page.fill('#apps-search', named ? 'bank' : 'BANK');
  check('apps: search', (await page.locator('#apps-list li').count()) === 1 && (await rows())[0].includes('com.bank.app'), (await rows()).join('|'));
  await page.fill('#apps-search', 'zzz');
  check('apps: nothing found', (await t.text('#apps-empty')) === 'No app matches.' && await page.isVisible('#apps-empty'));
  await page.fill('#apps-search', '');
  await t.clearToast();
  await tap('com.bank.app');
  const rule = (uid) => { try { return fs.readFileSync(path.join(t.STATE, 'approute.4'), 'utf8').split('\n').includes(String(uid)); } catch { return false; } };
  check('apps: chosen, applied', await t.toast('Applied') && rule(10200), await t.text('#toast'));
  check('apps: chosen: in the list', list() === 'com.bank.app', list());
  await t.shot('apps');
  await page.click('.switch:has(#apps-system)');
  check('apps: system apps on request', (await rows()).some((r) => r.includes('com.android.browser')), (await rows()).join('|'));
  // One uninstalled meanwhile is still shown, to be taken off the list.
  fs.appendFileSync(path.join(data, 'lists/apps.list'), 'com.gone.app\n');
  await open();
  const r1 = await rows();
  check('apps: chosen ones first', r1.slice(0, 2).join('|').includes('com.bank.app') && r1.slice(0, 2).join('|').includes('com.gone.app'), r1.join('|'));
  check('apps: an uninstalled one says so', r1.some((r) => r.includes('com.gone.app') && r.includes('Not installed')), r1.join('|'));
  await t.clearToast();
  await tap('com.gone.app');
  await t.toast('Applied');
  check('apps: the uninstalled one taken off', list() === 'com.bank.app', list());
  // Refused (gone between the list and the tap): the switch goes back.
  fs.rmSync(path.join(tmp, 'userde/0/com.game.fun'), { recursive: true });
  await tap('com.game.fun');
  check('apps: refused: says why', await t.toast('com.game.fun is not installed'), await t.text('#toast'));
  check('apps: refused: switch back', !(await sw('com.game.fun').isChecked()));
  fs.mkdirSync(path.join(tmp, 'userde/0/com.game.fun')); t.own(path.join(tmp, 'userde/0/com.game.fun'), 10201);
  await page.click('#back-link');
  check('apps: one in Blocking', await t.until(() => /^1 app /.test(document.getElementById('apps-count').textContent)), await t.text('#apps-count'));
  // A search while a change is under way draws the rows anew: they show the
  // state it ends in.
  await open();
  await t.clearToast();
  await tap('com.bank.app');
  await page.fill('#apps-search', 'bank');
  check('apps: searched while applying: shown as asked', !(await sw('com.bank.app').isChecked()));
  await t.toast('Applied');
  check('apps: searched while applying: right in the end', !(await sw('com.bank.app').isChecked()) && await sw('com.bank.app').isEnabled() && list() === '', list());
  if (!named) return;
  // Before Android 11, lookups cannot be told apart by app.
  t.setState('sdk', '29\n');
  await open();
  check('apps: Android 10: says it may have no effect', await page.isVisible('#apps-old'));
  t.dropState('sdk');
  // A kernel that cannot do it; one yes is remembered until a start.
  t.setState('approute.old', '');
  fs.rmSync(path.join(data, 'run/apps.kernel'), { force: true });
  await open();
  check('apps: old kernel: says no app can be left out', await page.isVisible('#apps-unsupported') && await page.isHidden('#apps-old'));
  check('apps: old kernel: switches off', await sw('com.bank.app').isDisabled());
});
