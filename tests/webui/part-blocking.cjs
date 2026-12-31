// Blocking: the lists, one's own domains, the two settings applied at once.
'use strict';

const fs = require('fs');
const path = require('path');

require('./harness.cjs')(async (t) => {
  const { page, check } = t;
  const row = (r) => page.click(`[data-page="blocking"] a[href="#blocking/${r}"]`);
  await t.tab('blocking');
  await t.idle();
  check('empty state shown', await page.isVisible('#sources-empty'));
  check('empty state: no list blocks yet, apps\' own encrypted DNS aside', (await t.text('#sources-empty')).includes('Apart from apps\' own encrypted DNS servers, nothing is blocked until you add one.'), await t.text('#sources-empty'));
  check('own rules: none yet', (await t.text('#always-count')) === 'None' && (await t.text('#never-count')) === 'None');

  // Add a preset list; it downloads in the background.
  await row('add');
  await page.click('button[aria-label="Add HaGeZi Pro"]');
  check('preset: reads "Added"', await t.until(() => [...document.querySelectorAll('#presets li')].some((l) => l.textContent.includes('HaGeZi Pro') && l.textContent.endsWith('Added'))));
  check('preset: no button any more', (await page.locator('button[aria-label="Add HaGeZi Pro"]').count()) === 0);
  await page.click('#back-link');
  check('preset list added and downloaded', await t.has('#sources', '1,501 domains', 30000), await t.text('#sources'));
  check('add command quoted', t.executed.some((c) => c.endsWith("'list-add' 'https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro.txt' 'HaGeZi Pro'")));
  check('blocked total updated', await t.is('#blocked-total', '· 1,501 domains'), await t.text('#blocked-total'));
  // Its address and Remove show after a tap; its switch applies.
  check('list: address hidden at first', await page.isHidden('#sources .item-more'));
  await page.click('#sources .item-open');
  check('list: address after a tap', await page.isVisible('#sources .item-more') && (await t.text('#sources .item-more')).includes('wildcard/pro.txt'));
  await page.click('#sources .switch');
  check('list: switched off', await t.toast('HaGeZi Pro disabled') && await t.is('#blocked-total', '· 0 domains') && /\t0\tHaGeZi Pro/.test(t.file('lists/sources.list')), t.file('lists/sources.list'));
  check('list: still open after it', await page.isVisible('#sources .item-more'));
  await page.click('#sources .switch');
  // Its message comes after the total at times, and would hide the next one.
  check('list: switched on', await t.toast('HaGeZi Pro enabled') && await t.is('#blocked-total', '· 1,501 domains'));
  // GitHub does not have it any more: from his mirror, and the page says so.
  t.setState('curl.gone', 'https://raw.githubusercontent.com/hagezi/\n');
  await page.click('#update-btn');
  check('list: from a mirror when its own address fails', await t.has('#sources', 'just now from hagezi-mirror.dnsbunker.org', 30000), await t.text('#sources'));
  t.dropState('curl.gone');
  // Its mirrors: those the module knows, and one's own before them.
  const mirrorField = page.getByLabel('Another address for HaGeZi Pro');
  const shownMirrors = () => page.locator('#sources .mirrors li .grow').allTextContents();
  check('mirrors: the built-in ones are shown', (await shownMirrors()).join(' ') === 'https://hagezi-mirror.dnsbunker.org/wildcard/pro.txt https://gitlab.com/hagezi/mirror/-/raw/main/dns-blocklists/wildcard/pro.txt'
    && (await t.text('#sources .mirrors')).includes('Built in'), (await shownMirrors()).join(' '));
  await mirrorField.fill('http://mine.example.org/pro.txt');
  await mirrorField.press('Enter');
  check('mirrors: https only', await t.toast('Only https:// addresses are supported.'), await t.text('#toast'));
  // What is being typed stays, whatever changes meanwhile.
  await mirrorField.fill('https://mine.example.org/pr');
  const drawnAnew = t.executed.filter((c) => c.includes("'lists'")).length;
  const id = t.file('lists/sources.list').split('\t')[0];
  await t.ctl('list-enable', id, '0'); await t.ctl('list-enable', id, '1');
  for (let i = 0; i < 200 && t.executed.filter((c) => c.includes("'lists'")).length < drawnAnew + 3; i++) await page.waitForTimeout(100);
  check('mirrors: a field being typed in stays', (await mirrorField.inputValue()) === 'https://mine.example.org/pr' && await mirrorField.evaluate((field) => field === document.activeElement));
  await mirrorField.pressSequentially('o.txt');
  await mirrorField.press('Enter');
  check('mirrors: one added', await t.toast('Mirror added') && await t.has('#sources .mirrors', 'https://mine.example.org/pro.txt'), await t.text('#toast'));
  check('mirrors: asked before the built-in ones', (await shownMirrors())[0] === 'https://mine.example.org/pro.txt' && (await shownMirrors()).length === 3, (await shownMirrors()).join(' '));
  check('mirrors: kept', t.file('lists/mirrors.list') === `${id}\thttps://mine.example.org/pro.txt\n`, t.file('lists/mirrors.list'));
  check('mirrors: the field is empty again', (await mirrorField.inputValue()) === '');
  await t.shot('list-mirrors', '#sources .mirrors');
  await mirrorField.fill('https://mine.example.org/pro.txt'); await mirrorField.press('Enter');
  check('mirrors: none twice', await t.toast('that mirror is already added'), await t.text('#toast'));
  check('mirrors: a refused one can be corrected', (await mirrorField.inputValue()) === 'https://mine.example.org/pro.txt');
  await mirrorField.fill('');
  await page.getByLabel('Remove the mirror https://mine.example.org/pro.txt').click();
  check('mirrors: removed', await t.toast('Mirror removed') && await t.hasNot('#sources .mirrors', 'mine.example.org') && t.file('lists/mirrors.list') === '', t.file('lists/mirrors.list'));
  // One by its address.
  await row('add');
  await page.fill('#custom-url', 'http://lists.example.org/x.txt');
  await page.click('#add-btn');
  check('custom list: https only', await t.toast('Only https:// lists are supported.'), await t.text('#toast'));
  await page.fill('#custom-url', 'https://lists.example.org/pro.txt');
  await page.fill('#custom-name', 'Mine');
  await page.click('#add-btn');
  check('custom list: added, the form emptied', await t.toast('Added Mine; downloading…') && (await page.inputValue('#custom-url')) === '');
  await page.click('#back-link');
  check('custom list: shown', await t.has('#sources', 'Mine'));
  await page.selectOption('#refresh', '48');
  check('refresh interval saved', await t.toast('Refresh interval saved'));
  await page.click('#update-btn');
  check('update now: says when it is done', await t.has('#update-status', 'Last update just now', 30000), await t.text('#update-status'));

  // Never block: normalised; hostile input is quoted and rejected.
  await row('never');
  await page.fill('#allow-input', 'https://Ads.Example.com/path');
  await page.press('#allow-input', 'Enter');
  check('allowlist entry added', await t.has('#allow', 'ads.example.com') && await page.isHidden('#allow-empty'));
  check('allowlist entry: field emptied', await t.until(() => document.getElementById('allow-input').value === ''));
  // Another one while the first is still being applied: neither is lost.
  t.slow = 'allow-add';
  await page.fill('#allow-input', 'one.example.org'); await page.press('#allow-input', 'Enter');
  await page.fill('#allow-input', 'two.example.org'); await page.press('#allow-input', 'Enter');
  check('allowlist: two quickly', await t.has('#allow', 'one.example.org') && await t.has('#allow', 'two.example.org'), await t.text('#allow'));
  t.slow = null;
  await page.click('button[aria-label="Remove one.example.org from Never block"]');
  await page.click('button[aria-label="Remove two.example.org from Never block"]');
  check('allowlist: two removed', await t.until(() => document.querySelectorAll('#allow li').length === 1), await t.text('#allow'));
  await page.fill('#allow-input', "x.com';touch /tmp/pwned-unbound;'");
  await page.press('#allow-input', 'Enter');
  check('bad domain rejected with error toast', await t.has('#toast.bad', 'invalid domain'), await t.text('#toast'));
  check('bad domain: back in the field to correct', await t.until(() => document.getElementById('allow-input').value.startsWith('x.com')));
  check('hostile input passed as one quoted argument', t.executed.some((c) => c.includes(`'allow-add' 'x.com'\\''`)));
  check('no command injection', !fs.existsSync('/tmp/pwned-unbound'));
  await page.click('#back-link');
  check('own rules: counted', await t.is('#never-count', '1 domain'), await t.text('#never-count'));

  // A blocklist Unbound cannot load (too-big.example, see the fake unbound)
  // is rolled back; Home says so until one loads.
  await row('always');
  await page.fill('#own-input', 'too-big.example');
  await page.press('#own-input', 'Enter');
  check('rollback reported in a toast', await t.has('#toast.bad', 'previous one', 30000), await t.text('#toast'));
  await t.tab('home');
  check('rollback shown as a warning', await t.has('#warnings', 'could not load the new blocklist'));
  await t.shot('blocklist-rollback');
  await t.tab('blocking'); await row('always');
  await page.click('button[aria-label="Remove too-big.example from Always block"]');
  await t.tab('home');
  check('warning gone once a blocklist loads', await t.hasNot('#warnings', 'could not load', 30000));
  await t.tab('blocking'); await row('always');
  await page.fill('#own-input', '*.Tracker.Example.net');
  await page.press('#own-input', 'Enter');
  check('own blocklist entry added', await t.has('#own', 'tracker.example.net'));
  check('own block command quoted', t.executed.some((c) => c.endsWith("'block-add' '*.Tracker.Example.net'")));
  await page.fill('#own-input', 'ads*.example.com');
  await page.press('#own-input', 'Enter');
  check('partial wildcard rejected with explanation', await t.has('#toast', 'partial patterns'));

  // Names from the data directory are rendered as text, never HTML.
  fs.appendFileSync(path.join(t.data, 'lists/sources.list'), 'aaaaaaaaaaaa\t0\t<img src=x onerror="window.__pwned=1">\thttps://evil.example/x\n');
  await page.click('#back-link');
  await t.has('#sources', '<img');
  check('html in names is not executed', !(await page.evaluate(() => window.__pwned)));
  check('html in names is not parsed', (await t.text('#sources')).includes('<img') && (await page.$$('#sources img')).length === 0);
  // Two-step remove.
  await page.click('#sources li:has-text("<img") .item-open');
  const btn = page.locator('button[aria-label^="Remove <img"]');
  await btn.click();
  check('remove asks first', (await btn.textContent()) === 'Tap again to remove');
  await t.shot('list-remove');
  await btn.click();
  check('list removed after confirm', await t.hasNot('#sources', '<img'));

  // Applied at once. Apps' own encrypted DNS is in options.conf.
  const options = () => t.file('options.conf');
  const doh = 'label.toggle:has(input[name=BLOCK_DOH])';
  const pid = t.file('run/unbound.pid');
  check('apps\' own encrypted DNS: switch on by default', await page.isChecked('input[name=BLOCK_DOH]'));
  check('apps\' own encrypted DNS: labelled', (await t.text(doh)).includes('Stop apps using their own encrypted DNS'));
  check('apps\' own encrypted DNS: says what still gets past', (await t.text(doh)).includes('Apps that reach such a server by its address still get past.'));
  check('apps\' own encrypted DNS: on in options.conf', options().includes('local-zone: "dns.google." always_nxdomain'));
  await t.clearToast();
  await page.click(`${doh} .switch`);
  check('apps\' own encrypted DNS: turned off', await t.toast('Applied') && t.file('settings.conf').includes('BLOCK_DOH=0'), await t.text('#toast'));
  check('apps\' own encrypted DNS: off in options.conf', !options().includes('dns.google'));
  await t.clearToast();
  await page.click(`${doh} .switch`);
  check('apps\' own encrypted DNS: back on', await t.toast('Applied') && !t.file('settings.conf').includes('BLOCK_DOH=') && options().includes('local-zone: "dns.google." always_nxdomain'));
  // Hotspot devices: firewall rules, so nothing of Unbound's changes.
  const hot = 'label.toggle:has(input[name=HOTSPOT])';
  check('hotspot: switch on by default', await page.isChecked('input[name=HOTSPOT]'));
  check('hotspot: labelled', (await t.text(hot)).includes('Filter hotspot devices'));
  check('hotspot: says what still gets past', (await t.text(hot)).includes('encrypted DNS'));
  const before = options();
  await t.clearToast();
  await page.click(`${hot} .switch`);
  check('hotspot: turned off', await t.toast('Applied') && t.file('settings.conf').includes('HOTSPOT=0'), await t.text('#toast'));
  await t.clearToast();
  await page.click(`${hot} .switch`);
  check('hotspot: back on', await t.toast('Applied') && !t.file('settings.conf').includes('HOTSPOT='));
  check('hotspot: Unbound\'s options unchanged', options() === before);
  await t.clearToast();
  await page.selectOption('[name=BLOCK_ANSWER]', 'null');
  check('blocked names answer: applied', await t.toast('Applied') && t.file('settings.conf').includes('BLOCK_ANSWER=null') && t.file('blocklist.conf').includes('always_null') && !t.file('blocklist.conf').includes('always_nxdomain'), t.file('settings.conf'));
  check('neither restarts Unbound', t.file('run/unbound.pid') === pid);
  // Refused: the control goes back to what is set.
  await t.ctl('settings-apply', 'BLOCK_ANSWER=nxdomain');
  await page.evaluate(() => { document.querySelector('[name=BLOCK_ANSWER] option[value=null]').value = 'nonsense'; });
  await t.clearToast();
  await page.selectOption('[name=BLOCK_ANSWER]', 'nonsense');
  check('refused: says why, and goes back', await t.until(() => document.querySelector('#toast.bad') && document.querySelector('[name=BLOCK_ANSWER]').value === 'nxdomain'), await t.text('#toast'));
});
