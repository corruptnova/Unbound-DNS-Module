// How the page runs commands and reads the state.
'use strict';

require('./harness.cjs')(async (t) => {
  const { page, check } = t;
  // A read from before an action that is answered after it: the switch does
  // not go back to what it was, not even for a moment.
  await t.idle();
  t.slow = "'status'";
  const reads = () => t.executed.filter((c) => c.endsWith("'status'")).length;
  for (let n = reads(), i = 0; reads() === n && i < 100; i++) await page.waitForTimeout(50);
  await page.evaluate(() => {
    const sw = document.getElementById('redirect-switch');
    window.seen = [];
    window.look = setInterval(() => { if (window.seen.at(-1) !== sw.checked) window.seen.push(sw.checked); }, 5);
  });
  await page.click('.switch:has(#redirect-switch)');
  await t.is('#status-text', 'Redirect off', 20000);
  t.slow = null;
  const seen = await page.evaluate(() => { clearInterval(window.look); return window.seen.join(); });
  check('a late answer does not flip the switch back', seen === 'true,false' || seen === 'false', seen);
  await page.click('.switch:has(#redirect-switch)');
  await t.protecting();
  if (t.scheme === 'dark') return;

  // ksu.spawn that cannot start falls back to exec (once); spawn that only
  // reports an error ends in a failure, not a hang. Polls off meanwhile.
  await page.evaluate(() => { acting++; });
  await t.idle();
  const fb = await page.evaluate(async () => {
    const orig = window.ksu.spawn;
    const execs = window.__used.exec;
    window.ksu.spawn = () => { throw new Error('not here'); };
    let ok;
    try { ok = (await ctl('status')).includes('"running"'); } finally { window.ksu.spawn = orig; }
    const n = window.__used.exec - execs;
    window.__used.exec = execs;
    return { ok, n };
  });
  check('spawn that cannot start falls back to exec', fb.ok && fb.n === 1, JSON.stringify(fb));
  const er = await page.evaluate(async () => {
    const orig = window.ksu.spawn;
    window.ksu.spawn = (cmd, args, opts, name) => {
      setTimeout(() => { const e = new Error('cannot run'); e.exitCode = 127; window[name].emit('error', e); });
    };
    try { await ctl('status'); return 'resolved'; } catch (e) { return e.message; } finally { window.ksu.spawn = orig; acting--; }
  });
  check('spawn error without exit fails', er === 'cannot run', er);
  // The module cannot be asked: Home says so, and recovers by itself.
  await page.evaluate(() => { window.__spawn = window.ksu.spawn; window.ksu.spawn = (c, a, o, n) => setTimeout(() => window[n].emit('exit', 1)); });
  check('no answer: says so', await t.is('#status-text', 'Cannot reach the module', 8000) && await page.isDisabled('#redirect-switch'));
  await page.evaluate(() => { window.ksu.spawn = window.__spawn; });
  check('no answer: recovers', await t.protecting(8000) && await page.isEnabled('#redirect-switch'));
  // A status read slower than the 3 s poll: the next poll waits for it, so
  // reads never pile up, also when tabs are changed meanwhile.
  t.setState('settings-delay', '7\n');
  await page.waitForTimeout(4000);    // a read under way, if one was not already
  t.statusRuns.max = t.statusRuns.now;
  await t.tab('blocking'); await t.tab('home');
  await page.waitForTimeout(9000);
  t.dropState('settings-delay');
  check('slow status reads do not pile up', t.statusRuns.max <= 1, JSON.stringify(t.statusRuns));
  // Only what is on screen is read.
  await t.tab('settings'); await page.click('a[href="#settings/cache"]');
  await t.idle();
  const n = t.executed.length;
  await page.waitForTimeout(7000);
  check('nothing is read on a page that shows no state', t.executed.length === n, t.executed.slice(n).join('; '));
});
