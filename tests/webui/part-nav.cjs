// Tabs, pages and Back; the bar and the keyboard; unsaved settings on the
// other tabs.
'use strict';

require('./harness.cjs')(async (t) => {
  const { page, check } = t;
  // now PAGE [SECTION]: the address says PAGE, and SECTION of the page shows.
  // go NAME PAGE [SECTION]: a check of that.
  const at = () => page.evaluate(() => [location.hash.slice(1) || 'home', document.querySelector('.page:not([hidden])').dataset.page].join(' '));
  const now = async (p, section = p) => { await page.waitForTimeout(60); const a = await at(); check.last = a; return a === `${p} ${section}`; };
  const go = async (name, p, section) => check(name, await now(p, section), check.last);

  for (const [tab, title] of [['blocking', 'Blocking'], ['activity', 'Activity'], ['settings', 'Settings'], ['home', 'Unbound DNS']]) {
    await t.tab(tab);
    await go(`tab: ${tab}`, tab);
    check(`tab: ${tab}: its title`, (await t.text('h1')) === title, await t.text('h1'));
    check(`tab: ${tab}: marked`, (await page.getAttribute('#tab-' + tab, 'aria-current')) === 'page'
      && (await page.locator('#tabs [aria-current]').count()) === 1);
    check(`tab: ${tab}: no arrow`, await page.isHidden('#back-link'));
  }
  // Every page: its row opens it, its arrow goes back.
  const rows = await page.$$eval('.page a.nav-row, .page a.action-row', (as) => as.map((a) => a.getAttribute('href')));
  const pages = await page.$$eval('.page', (ss) => ss.map((s) => s.dataset.page));
  for (const p of pages.filter((x) => x.includes('/'))) {
    check(`page: ${p}: a row opens it`, rows.includes(`#${p}`));
    if (!p.startsWith('home/')) await t.tab(p.split('/')[0]);
    await page.click(`.page a[href="#${p}"]`);
    await go(`page: ${p}`, p);
    check(`page: ${p}: its title`, (await t.text('h1')) === (await page.getAttribute(`[data-page="${p}"]`, 'data-title')));
    check(`page: ${p}: its tab stays marked`, (await page.getAttribute(`#tab-${p.split('/')[0]}`, 'aria-current')) === 'page');
    await page.click('#back-link');
    await go(`page: ${p}: back to its tab`, p.split('/')[0]);
  }

  // Back: page, its tab, Home, out; not through every tab looked at.
  await t.open();
  await t.tab('settings'); await page.click('a[href="#settings/dns"]'); await go('back: on a page', 'settings/dns');
  await page.goBack(); await go('back: page to its tab', 'settings');
  await page.goBack(); await go('back: tab to Home', 'home');
  await t.tab('settings'); await page.click('a[href="#settings/dns"]');
  await t.tab('blocking'); await go('back: another tab from a page', 'blocking');
  await page.click('a[href="#blocking/never"]');
  await t.tab('activity'); await page.click('a.seg[href="#activity/log"]'); await go('activity: the log', 'activity/log', 'activity');
  await page.goBack(); await go('back: from any tab to Home', 'home');
  await page.goBack(); await page.waitForTimeout(100);
  check('back: from Home out of the WebUI', page.url() === 'about:blank', page.url());
  // A tap on the tab one is in: its own page, then the top.
  await t.open();
  await t.tab('settings'); await page.click('a[href="#settings/privacy"]');
  await t.tab('settings'); await go('tab again: to its own page', 'settings');
  await page.evaluate(() => scrollTo(0, 60));
  await t.tab('settings');
  check('tab again: to the top', await t.until(() => scrollY === 0));
  await page.goBack(); await go('tab again: Home is still next', 'home');
  await page.click('.nums a[href="#activity/numbers"]'); await go('Home: a number opens Activity', 'activity/numbers', 'activity');
  // Quick taps while Back is still under way end where the last one said.
  await t.tab('settings'); await page.click('a[href="#settings/dns"]');
  await page.evaluate(() => { document.getElementById('tab-home').click(); document.getElementById('tab-blocking').click(); });
  await go('quick taps: the last one counts', 'blocking');
  // A reload stays on the page, with its tab and Home below it.
  await t.tab('settings'); await page.click('a[href="#settings/cache"]');
  await page.reload(); await go('reload: stays', 'settings/cache');
  await t.open('settings/cache'); await go('opened at a page', 'settings/cache');
  await page.goBack(); await go('opened at a page: Back to its tab', 'settings');
  // Two taps before the first has got to its place: Back still goes to Home.
  const quickly = (...ids) => page.evaluate((x) => { for (const i of x) document.getElementById(i).click(); }, ids);
  const back = async (want) => { await page.goBack(); return t.until((w) => Nav.page === w, want, 5000); };
  await t.tab('settings'); await page.click('.page a[href="#settings/dns"]');
  await quickly('tab-home', 'tab-blocking');
  check('two quick taps: the second counts', await t.until(() => Nav.page === 'blocking'), await at());
  check('two quick taps: Back goes to Home', await back('home'), await at());
  await t.tab('settings'); await page.click('.page a[href="#settings/dns"]');
  await quickly('tab-activity', 'tab-home');
  check('two quick taps, the second Home', await t.until(() => Nav.page === 'home'), await at());
  check('two quick taps: Home is at the bottom', (await page.evaluate(() => (history.state && history.state.depth) || 0)) === 0, await at());

  await t.open('no/such'); check('an unknown page is Home', (await at()).endsWith(' home'));

  // The keyboard: the bar goes while a field is typed in, and comes back.
  await t.open('blocking/never');
  await page.click('#allow-input');
  check('typing: the tabs stay until the keyboard opens', await page.isVisible('#tabs'));
  await page.setViewportSize({ width: 390, height: 500 });
  check('typing: no tabs over the keyboard', await t.until(() => document.getElementById('tabs').offsetParent === null
    && getComputedStyle(document.getElementById('tabs')).display === 'none'));
  await t.shot('typing');
  await page.setViewportSize({ width: 390, height: 844 });
  check('typing: the tabs are back', await t.until(() => getComputedStyle(document.getElementById('tabs')).display !== 'none'));
  await page.setViewportSize({ width: 844, height: 390 });
  check('turned sideways while in a field: the tabs stay', await page.isVisible('#tabs'));
  await page.setViewportSize({ width: 390, height: 844 });

  // A change not applied yet: kept on the way through other tabs, where only
  // the dot says so; a setting applied at once meanwhile does not touch it.
  await t.open('settings/dns');
  await page.check('input[name=RESOLVER][value=quad9]');
  await page.click('#back-link'); await page.click('a[href="#settings/cache"]');
  await page.selectOption('[name=CACHE_SIZE]', 'large');
  check('unsaved: counted over all pages', (await t.text('#apply-summary')) === '2 unsaved changes', await t.text('#apply-summary'));
  await t.shot('settings-unsaved');
  await t.tab('blocking');
  check('unsaved: no Apply on another tab', await page.isHidden('#apply-bar'));
  check('unsaved: a dot on Settings', await page.locator('#tab-settings.dirty').count() === 1);
  await page.waitForSelector('[data-page="blocking"]:not(.loading)');
  await t.clearToast();
  await page.click('label.toggle:has([name=BLOCK_DOH]) .switch');
  check('at once: applied', await t.toast('Applied') && t.file('settings.conf').includes('BLOCK_DOH=0'), await t.text('#toast'));
  check('at once: nothing else applied', !t.file('settings.conf').includes('quad9') && !t.file('settings.conf').includes('CACHE_SIZE'), t.file('settings.conf'));
  await t.tab('settings');
  check('unsaved: still there', await page.isVisible('#apply-bar') && (await t.text('#apply-summary')) === '2 unsaved changes', await t.text('#apply-summary'));
  // Read anew while the settings changed elsewhere: only the untouched follow.
  await t.ctl('settings-apply', 'QNAME_MIN=0', 'CACHE_SIZE=small');
  await t.tab('home'); await t.tab('settings');
  check('unsaved: another setting follows', await t.until(() => !document.querySelector('[name=QNAME_MIN]').checked));
  check('unsaved: what was chosen stays', (await page.inputValue('[name=CACHE_SIZE]')) === 'large'
    && await page.isChecked('input[name=RESOLVER][value=quad9]') && (await t.text('#apply-summary')) === '2 unsaved changes', await t.text('#apply-summary'));
  await t.clearToast();
  await page.click('#apply-btn');
  check('unsaved: applied together', await t.toast('Applied') && /RESOLVER=quad9/.test(t.file('settings.conf')) && /CACHE_SIZE=large/.test(t.file('settings.conf')), t.file('settings.conf'));
  check('applied: no dot, no bar', await page.locator('#tab-settings.dirty').count() === 0 && await page.isHidden('#apply-bar'));
});
