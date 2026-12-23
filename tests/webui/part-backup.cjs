// Settings > Backup.
'use strict';

const fs = require('fs');
const path = require('path');

require('./harness.cjs')(async (t) => {
  const { page, check } = t;
  const DL = path.join(t.tmp, 'Download');
  const val = (n) => page.inputValue(`[name="${n}"]`);
  const open = () => t.open('settings/backup');
  await t.ctl('settings-apply', 'CACHE_MIN_TTL=120', 'RESOLVER=custom', 'FORWARDERS=45.90.28.0#abc123.dns.nextdns.io');
  await t.ctl('allow-add', 'other.example.com');
  await t.ctl('allow-add', 'kept.example.com');
  await open();
  check('backup: none yet', await t.is('#backups-empty', 'No backups in Download.'), await t.text('#backups-empty'));
  check('backup: says it is not encrypted', (await t.text('#backup-card')).includes("isn't encrypted"));
  await page.click('#backup-save');
  check('backup: saved', await t.toast('Saved to Download'), await t.text('#toast'));
  await page.waitForSelector('#backups li');
  const [file] = fs.readdirSync(DL);
  check('backup: listed', (await t.text('#backups')).includes(file), await t.text('#backups'));
  // custom.conf from a file any app could have written: its lines are shown.
  const cfile = 'unbound-dns-backup-custom.txt';
  fs.writeFileSync(path.join(DL, cfile), `unbound-dns-backup 1\n[custom.conf]\n${Buffer.from('server:\n  # mine\n  version: "<img src=x onerror=alert(1)>"\n').toString('base64')}\n[end]\n`);
  await open();
  await page.click(`#backups li:has-text("${cfile}") button`);
  await page.waitForSelector('#backups .backup-custom');
  check('backup: custom.conf\'s lines shown', (await page.textContent('#backups .backup-custom')) === 'server:\nversion: "<img src=x onerror=alert(1)>"', await page.textContent('#backups .backup-custom'));
  await t.shot('backup-custom');
  fs.rmSync(path.join(DL, cfile));
  // Something else chosen since, and a line in the file nobody can use.
  await t.ctl('settings-apply', 'CACHE_MIN_TTL=0', 'RESOLVER=quad9');
  await t.ctl('allow-remove', 'kept.example.com');
  fs.writeFileSync(path.join(DL, file), fs.readFileSync(path.join(DL, file), 'utf8').replace('[apps]\n', '[apps]\n<img src=x onerror=alert(1)>\n'));
  await open();
  await page.click('#backups li button');
  await page.waitForSelector('#backups .backup-info');
  const info = await t.text('#backups .backup-info');
  for (const w of ['Custom servers (encrypted)', '45.90.28.0#abc123.dns.nextdns.io', '1 app left out: not valid', '2 allowed']) {
    check(`backup: shown: ${w}`, info.includes(w), info);
  }
  await t.shot('backup', '#backups');
  await t.noSideways('backup');
  // A change not applied yet: restoring replaces that too.
  await page.click('#back-link'); await page.click('a[href="#settings/cache"]');
  await page.selectOption('[name=THREADS]', '3');
  await page.click('#back-link'); await page.click('a[href="#settings/backup"]');
  await t.idle();
  await page.click('#backups li button');
  const rst = page.locator('#backups button:has-text("Restore")');
  await rst.click();
  check('backup: restore asks first', (await rst.count()) === 0 && (await t.text('#backups')).includes('Tap again to replace'), await t.text('#backups'));
  check('backup: nothing changed yet', (await val('CACHE_MIN_TTL')) === '0');
  await page.click('#backups button:has-text("Tap again to replace")');
  check('backup: restored', await t.toast('Restored'), await t.text('#toast'));
  check('backup: the form shows it', (await val('CACHE_MIN_TTL')) === '120' && (await page.inputValue('#forwarders')).includes('45.90.28.0 abc123.dns.nextdns.io'));
  check('backup: nothing left to apply', await page.isHidden('#apply-bar') && (await val('THREADS')) === '1', await t.text('#apply-summary'));
  check('backup: the allowlist too', t.file('lists/allow.list').includes('kept.example.com'));
  check('backup: closed again', await t.until(() => !document.querySelector('#backups .backup-info')));
  // Swapped since it was shown: refused, said at the top.
  await page.click('#backups li button');
  await page.waitForSelector('#backups .backup-info');
  fs.appendFileSync(path.join(DL, file), '\n');
  await page.click('#backups button:has-text("Restore")');
  await page.click('#backups button:has-text("Tap again to replace")');
  check('backup: changed since shown: refused', await t.has('#apply-error:not([hidden])', 'has changed since it was shown'), await t.text('#apply-error'));
});
