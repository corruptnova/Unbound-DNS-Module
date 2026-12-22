// WebUI end-to-end: the page runs in Chromium with a fake `ksu.exec` that
// executes the real ctl.sh (against tests/stubs), so clicks go all the way
// through the control script.
//
//   node tests/webui/webui.test.cjs [--screenshots DIR]
'use strict';

const { chromium } = require('playwright');
const { execFileSync, spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const REPO = path.resolve(__dirname, '../..');
const SHOTS = process.argv.includes('--screenshots')
  ? path.resolve(process.argv[process.argv.indexOf('--screenshots') + 1]) : null;

// Viewport screenshot of a state worth seeing (only with --screenshots),
// scrolled so TARGET is in view.
async function shot(page, name, target) {
  if (!SHOTS) return;
  if (target) await target.scrollIntoViewIfNeeded();
  await page.waitForTimeout(400); // let transitions settle
  await page.screenshot({ path: path.join(SHOTS, `${name}.png`) });
}

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'unbound-webui-'));
const MOD = path.join(tmp, 'module');
const STATE = path.join(tmp, 'state');
fs.cpSync(path.join(REPO, 'module'), MOD, { recursive: true });
fs.mkdirSync(path.join(MOD, 'bin'), { recursive: true });
for (const f of fs.readdirSync(path.join(REPO, 'tests/stubs/bin'))) {
  fs.copyFileSync(path.join(REPO, 'tests/stubs/bin', f), path.join(MOD, 'bin', f));
  fs.chmodSync(path.join(MOD, 'bin', f), 0o755);
}
fs.writeFileSync(path.join(MOD, 'bin/BUILDINFO'), 'abi=x86_64\nunbound=1.26.2 openssl=3.5.9\n');
fs.writeFileSync(path.join(MOD, 'module.prop'), 'id=unbound-dns\nversion=v1.26.2-r1\n');
fs.mkdirSync(path.join(STATE, 'www'), { recursive: true });
fs.mkdirSync(path.join(STATE, 'settings'), { recursive: true });
fs.writeFileSync(path.join(STATE, 'settings/private_dns_mode'), 'off\n');
fs.writeFileSync(path.join(STATE, 'www/pro.txt'),
  Array.from({ length: 1500 }, (_, i) => `*.tracker${i}.example.net`).join('\n') + '\n*.ads.example.com\n');
fs.writeFileSync(path.join(tmp, 'ca.pem'), 'fake\n');

const shell = (() => {
  try { execFileSync('busybox', ['true']); return ['busybox', 'sh']; } catch { return ['sh']; }
})();
const env = {
  ...process.env,
  PATH: `${path.join(REPO, 'tests/stubs')}:${process.env.PATH}`,
  ASH_STANDALONE: '1',
  STUB_STATE: STATE,
  UNBOUND_MODDIR: MOD,
  UNBOUND_DATA: path.join(tmp, 'data'),
  UNBOUND_APPDATA: path.join(tmp, 'appdata'),
  UNBOUND_USERDATA: path.join(tmp, 'userdata'),
  UNBOUND_USERDE: path.join(tmp, 'userde'),
  UNBOUND_DOWNLOAD: path.join(tmp, 'Download'),
  UNBOUND_NO_BUSYBOX_REEXEC: '1',
  UNBOUND_POLL: '1',
  UNBOUND_HEALTH: '1',
  UNBOUND_HEALTH_RETRY: '1',
  UNBOUND_IF_INET6: path.join(tmp, 'if_inet6'),
  UNBOUND_APPLY_TIMEOUT: '10',
  UNBOUND_CA_BUNDLE: path.join(tmp, 'ca.pem'),
  UNBOUND_PROC_NET_UDP: path.join(STATE, 'proc_net_udp'),
};

// own DIR UID: an app's folder belongs to the app. CI runs this as an ordinary
// user, who may not give a folder away but may use sudo.
function own(dir, uid) {
  if (process.getuid() === 0) fs.chownSync(dir, uid, uid);
  else execFileSync('sudo', ['-n', 'chown', `${uid}:${uid}`, dir]);
}

// Apps on the phone: what Android's package list says, and each app's folder.
const APPS = [['com.bank.app', 10200, 'user'], ['com.game.fun', 10201, 'user'], ['com.android.browser', 10050, 'system']];
fs.writeFileSync(path.join(STATE, 'packages'), APPS.map((a) => a.join(' ')).join('\n') + '\n');
for (const [pkg, uid] of APPS) {
  fs.mkdirSync(path.join(tmp, 'userde/0', pkg), { recursive: true });
  own(path.join(tmp, 'userde/0', pkg), uid);
}

const executed = [];
// Status reads running at once, now and at the most.
const statusRuns = { now: 0, max: 0 };
// While set, reading custom.conf takes 2 s, as on a slow phone or CI machine.
let slowCustomGet = false;
// While set, these fields replace the real ones in what "ctl.sh status"
// answers: for a state the stubs do not hold still, such as Unbound gone and
// its redirect not yet removed.
let statusPatch = null;
async function run(cmd) {
  executed.push(cmd);
  if (slowCustomGet && cmd.includes('custom-get')) await new Promise((r) => setTimeout(r, 2000));
  const isStatus = /ctl\.sh '?status'?$/.test(cmd);
  if (isStatus) { statusRuns.now++; statusRuns.max = Math.max(statusRuns.max, statusRuns.now); }
  const real = cmd.split('/data/adb/modules/unbound-dns').join(MOD);
  return new Promise((resolve) => {
    const p = spawn(shell[0], [...shell.slice(1), '-c', real], { env });
    let stdout = ''; let stderr = '';
    p.stdout.on('data', (d) => { stdout += d; });
    p.stderr.on('data', (d) => { stderr += d; });
    p.on('close', (code) => {
      if (isStatus) statusRuns.now--;
      if (isStatus && statusPatch && code === 0) stdout = `${JSON.stringify({ ...JSON.parse(stdout), ...statusPatch })}\n`;
      resolve({ errno: code, stdout, stderr });
    });
  });
}

let failures = 0;
function check(name, ok, detail = '') {
  if (ok) console.log(`ok   ${name}`);
  else { failures++; console.log(`FAIL ${name} ${detail}`); }
}

(async () => {
  const daemon = spawn(shell[0], [...shell.slice(1), path.join(MOD, 'ctl.sh'), 'daemon'], { env, stdio: 'ignore' });
  const browser = await chromium.launch();
  try {
    for (const scheme of ['light', 'dark']) {
      const page = await browser.newPage({ viewport: { width: 390, height: 844 }, colorScheme: scheme });
      const errors = [];
      page.on('pageerror', (e) => errors.push(e.message));
      await page.exposeFunction('__run', run);
      // Light: a manager with ksu.spawn, which runs the command in the
      // background and reports it like KernelSU does (a "data" event per
      // output line, then "exit", then "error" after a failure). Dark: one
      // with only ksu.exec.
      await page.addInitScript((withSpawn) => {
        window.__used = { exec: 0, spawn: 0 };
        window.ksu = {
          exec(cmd, opts, cb) {
            window.__used.exec++;
            window.__run(cmd).then((r) => window[cb](r.errno, r.stdout, r.stderr));
          },
        };
        if (!withSpawn) return;
        // KernelSU also tells the page about the phone's apps.
        window.ksu.listPackages = () => '[]';
        window.ksu.getPackagesInfo = (json) => JSON.stringify(JSON.parse(json).map((packageName) => ({
          packageName, appLabel: { 'com.bank.app': 'My Bank', 'com.game.fun': 'Fun <b>Game</b>' }[packageName] || packageName,
        })));
        const lines = (t) => (t === '' ? [] : t.replace(/\n$/, '').split('\n'));
        window.ksu.spawn = (cmd, args, opts, name) => {
          window.__used.spawn++;
          window.__run(cmd).then((r) => {
            const ev = [];
            lines(r.stdout).forEach((l) => ev.push((cp) => cp.stdout.emit('data', l)));
            lines(r.stderr).forEach((l) => ev.push((cp) => cp.stderr.emit('data', l)));
            ev.push((cp) => cp.emit('exit', r.errno));
            if (r.errno !== 0) ev.push((cp) => { const e = new Error(r.stderr); e.exitCode = r.errno; cp.emit('error', e); });
            ev.forEach((f, i) => setTimeout(() => { try { f(window[name]); } catch (e) { /* gone after exit, as on KernelSU */ } }, i));
          });
        };
      }, scheme === 'light');
      await page.goto('file://' + path.join(MOD, 'webroot/index.html'));

      if (scheme === 'light') {
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Protecting all DNS', null, { timeout: 20000 });
        check('status shows protecting', true);
        check('version shown', (await page.textContent('#stats')).includes('1.26.2'));
        check('ipv6 status shown', (await page.textContent('#stats')).includes('Redirected'));
        check('counting since shown', (await page.textContent('#stats-since')).startsWith('Counted since'));
        fs.writeFileSync(path.join(STATE, 'ub.queries'), '7\n');
        const reset = page.locator('button[aria-label="Reset statistics"]');
        await reset.click();
        check('stats reset asks first', (await reset.textContent()) === 'Tap again to reset');
        await reset.click();
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Statistics reset', null, { timeout: 15000 });
        await page.waitForFunction(() => /Queries\s*0/.test(document.getElementById('stats').textContent), null, { timeout: 15000 });
        check('stats reset to zero', true);
        // The DNS cache tile shows the size now and the limit; clearing it
        // empties it.
        fs.writeFileSync(path.join(STATE, 'ub.cached'), '2000\n');
        await page.waitForFunction(() => /Cached answers\s*2,000/.test(document.getElementById('stats').textContent), null, { timeout: 15000 });
        check('cache size and limit shown', /DNS cache\s*2\.1 of 24 MB/.test(await page.textContent('#stats')), await page.textContent('#stats'));
        await shot(page, 'cache-light', page.locator('#cache-btn'));
        await page.click('#cache-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'DNS cache cleared', null, { timeout: 15000 });
        await page.waitForFunction(() => /Cached answers\s*0/.test(document.getElementById('stats').textContent), null, { timeout: 15000 });
        check('cache cleared from the WebUI', fs.readFileSync(path.join(STATE, 'ub.cached'), 'utf8').trim() === '0');
        check('custom url fields hidden for presets', !(await page.isVisible('#custom-url')));
        check('empty state shown', await page.isVisible('#sources-empty'));
        check('empty state: no list blocks yet, apps\' own encrypted DNS aside', (await page.textContent('#sources-empty')).includes('Apart from apps\' own encrypted DNS servers, nothing is blocked until you add one.'), await page.textContent('#sources-empty'));

        // Add a preset list; it downloads in the background.
        await page.selectOption('#preset', { label: 'HaGeZi Pro' });
        await page.click('#add-btn');
        await page.waitForFunction(() => document.getElementById('sources').textContent.includes('1,501 domains'), null, { timeout: 30000 });
        check('preset list added and downloaded', true);
        check('add command quoted', executed.some((c) => c.endsWith("'list-add' 'https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro.txt' 'HaGeZi Pro'")));
        check('preset removed from picker', !(await page.textContent('#preset')).includes('HaGeZi Pro'));
        await page.waitForFunction(() => document.getElementById('blocked-total').textContent === '1,501 domains', null, { timeout: 10000 });
        check('blocked total updated', true);

        // Allowlist: normalised; hostile input is quoted and rejected.
        await page.fill('#allow-input', 'https://Ads.Example.com/path');
        await page.press('#allow-input', 'Enter');
        await page.waitForFunction(() => document.getElementById('allow').textContent.includes('ads.example.com'), null, { timeout: 10000 });
        check('allowlist entry added', true);
        await page.fill('#allow-input', "x.com';touch /tmp/pwned-unbound;'");
        await page.press('#allow-input', 'Enter');
        await page.waitForSelector('#toast.bad', { timeout: 10000 });
        check('bad domain rejected with error toast', (await page.textContent('#toast')).includes('invalid domain'));
        check('hostile input passed as one quoted argument',
          executed.some((c) => c.includes(`'allow-add' 'x.com'\\''`)));
        check('no command injection', !fs.existsSync('/tmp/pwned-unbound'));

        // A blocklist Unbound cannot load (too-big.example, see the fake
        // unbound) is rolled back; the page says so until one loads.
        await page.fill('#own-input', 'too-big.example');
        await page.press('#own-input', 'Enter');
        await page.waitForFunction(() => document.getElementById('toast').textContent.includes('previous one'), null, { timeout: 30000 });
        check('rollback reported in a toast', await page.isVisible('#toast.bad'));
        await page.waitForFunction(() => document.getElementById('warnings').textContent.includes('could not load the new blocklist'), null, { timeout: 15000 });
        check('rollback shown as a warning', true);
        await shot(page, 'blocklist-rollback-light', page.locator('#warnings'));
        await page.locator('button[aria-label="Remove too-big.example from my blocklist"]').click();
        await page.waitForFunction(() => !document.getElementById('warnings').textContent.includes('could not load'), null, { timeout: 30000 });
        check('warning gone once a blocklist loads', true);

        // Redirect off and on.
        await page.click('#redirect-btn');
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Redirect off', null, { timeout: 15000 });
        check('redirect turned off', true);
        await page.click('#redirect-btn');
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Protecting all DNS', null, { timeout: 15000 });
        check('redirect turned back on', true);

        // The Network card: one line, collapsed until opened; it stays as left.
        await page.waitForFunction(() => document.getElementById('net-line').textContent === 'Wi-Fi · all good', null, { timeout: 20000 });
        check('network card: one line when all is well', await page.isVisible('#net-dot.ok'));
        check('network card: collapsed at first', !(await page.$eval('#net-details', (d) => d.open)));
        check('network card: details hidden when collapsed', await page.isHidden('#net-kv'));
        await page.click('#net-details summary');
        await page.waitForFunction(() => document.getElementById('net-kv').textContent.includes('Unbound asks'), null, { timeout: 10000 });
        check('network card: what Unbound asks', (await page.textContent('#net-kv')).includes('Recursive'));
        check('network card: recent events', (await page.locator('#net-events li').count()) > 0);
        check('network card: no encrypted check with Recursive', await page.isHidden('#net-check'));
        // The card saves its state from its toggle event: wait for that
        // before reloading, or a slow runner reloads first.
        await page.waitForFunction(() => document.getElementById('net-details').open && localStorage.getItem('unbound.netOpen') === '1', null, { timeout: 10000 });
        await page.reload();
        await page.waitForFunction(() => document.getElementById('net-line').textContent.includes('·'), null, { timeout: 20000 });
        check('network card: still open after a reload', await page.$eval('#net-details', (d) => d.open));
        await shot(page, 'network-card-light', page.locator('#net-card'));
        // An encrypted resolver on a network that cuts it by the server's
        // name: the check says so, and offers Hide server name.
        await run('sh /data/adb/modules/unbound-dns/ctl.sh settings-apply RESOLVER=quad9');
        fs.mkdirSync(path.join(STATE, 'tls'), { recursive: true });
        fs.writeFileSync(path.join(STATE, 'tls/dns.quad9.net'), 'cut\n');
        await page.click('#net-check-btn');
        await page.waitForFunction(() => document.getElementById('net-verdict').textContent.includes("by the server's name"), null, { timeout: 20000 });
        check('check: cut with the name', (await page.textContent('#net-checks')).includes("With the server's name: cut off"));
        check('check: works without it', (await page.textContent('#net-checks')).includes('Without the name: works'));
        check('check: the fix offered', await page.isVisible('#net-fix-btn'));
        check('check: says it contacts 1.1.1.1', (await page.textContent('#net-check')).includes('also contacts 1.1.1.1 (Cloudflare) to read the time'));
        await shot(page, 'network-check-sni-light', page.locator('#net-check'));
        await page.click('#net-fix-btn');
        await page.waitForFunction(() => document.getElementById('net-verdict').textContent.includes('gets through'), null, { timeout: 30000 });
        check('fix: Hide server name turned on', fs.readFileSync(path.join(env.UNBOUND_DATA, 'settings.conf'), 'utf8').includes('HIDE_SNI=1'));
        check('fix: no longer offered', await page.isHidden('#net-fix-btn'));
        fs.rmSync(path.join(STATE, 'tls'), { recursive: true, force: true });
        await run('sh /data/adb/modules/unbound-dns/ctl.sh settings-apply RESOLVER=recursive HIDE_SNI=0');
        // A flood of forged replies made Unbound empty its cache.
        fs.writeFileSync(path.join(env.UNBOUND_DATA, 'run/unwanted.last'), `${Math.floor(Date.now() / 1000) - 60}\n`);
        await page.click('#net-details summary');
        await page.click('#net-details summary');
        await page.waitForFunction(() => document.getElementById('net-notes').textContent.includes('poison'), null, { timeout: 20000 });
        check('poisoning attempt: explained', (await page.textContent('#net-notes')).includes('emptied the cache'));
        check('poisoning attempt: in the line', (await page.textContent('#net-line')).includes('possible cache poisoning attempt'));
        fs.rmSync(path.join(env.UNBOUND_DATA, 'run/unwanted.last'));
        await page.click('#net-details summary');
        check('network card: closed again', !(await page.$eval('#net-details', (d) => d.open)));

        // Unbound runs but cannot resolve on this network (most lookups fail
        // and so does its probe): the redirect is held off, and the page
        // says why until Unbound resolves again.
        fs.writeFileSync(path.join(STATE, 'probe'), 'none\n');
        fs.writeFileSync(path.join(STATE, 'ub.miss'), '50\n');
        fs.writeFileSync(path.join(STATE, 'ub.servfail'), '50\n');
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Not blocking', null, { timeout: 20000 });
        check('held off shown in the status card', (await page.textContent('#status-sub')).includes('cannot resolve names on this network'));
        check('held off: red dot', await page.isVisible('#status-dot.bad'));
        await shot(page, 'cannot-resolve-light', page.locator('#status-text'));
        // The network's DNS servers appear (the supervisor looks within a
        // pass): Unbound forwards to them and keeps blocking.
        fs.writeFileSync(path.join(STATE, 'dns-servers'), ' /10.0.2.3 ');
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Network DNS fallback', null, { timeout: 20000 });
        check('network DNS fallback: amber dot', await page.isVisible('#status-dot.warn'));
        check('network DNS fallback: says blocking still works', (await page.textContent('#status-sub')).includes('Blocking still works'));
        await page.waitForFunction(() => document.getElementById('net-line').textContent.startsWith("Wi-Fi · network's DNS"), null, { timeout: 25000 });
        check('network card: the fallback in its line', await page.isVisible('#net-dot.warn'));
        await shot(page, 'network-dns-fallback-light', page.locator('#status-text'));
        // Unbound resolves again; leaving that network is looked at at once.
        fs.writeFileSync(path.join(STATE, 'probe'), '3\n');
        fs.unlinkSync(path.join(STATE, 'dns-servers'));
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Protecting all DNS', null, { timeout: 20000 });
        check('protecting again once Unbound resolves', true);

        // The Network card follows the status card at once, not at its own
        // slower poll: Unbound stopping and starting (a hot install's takeover).
        await page.waitForFunction(() => document.getElementById('net-line').textContent === 'Wi-Fi · all good', null, { timeout: 20000 });
        await run('sh /data/adb/modules/unbound-dns/ctl.sh stop');
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Not running', null, { timeout: 15000 });
        check('network card: follows Unbound stopping', await page.waitForFunction(
          () => document.getElementById('net-line').textContent.endsWith('Unbound is not running'), null, { timeout: 6000 },
        ).then(() => true, () => false));
        await run('sh /data/adb/modules/unbound-dns/ctl.sh start');
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Protecting all DNS', null, { timeout: 20000 });
        check('network card: follows Unbound starting', await page.waitForFunction(
          () => document.getElementById('net-line').textContent === 'Wi-Fi · all good', null, { timeout: 6000 },
        ).then(() => true, () => false));

        // Falling back off and Unbound down: the redirect stays, so the page
        // says DNS is blocked (not that apps use the network's DNS). On a
        // kernel without IPv6 NAT (the fake's ip6tables.nonat, from a fresh
        // start) the module rejects IPv6 DNS instead: run/redirect.v6 says
        // "blocked", written by the module, and the IPv6 tile shows it.
        await run('sh /data/adb/modules/unbound-dns/ctl.sh stop');
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Not running', null, { timeout: 15000 });
        fs.writeFileSync(path.join(STATE, 'ip6tables.nonat'), '');
        await run('sh /data/adb/modules/unbound-dns/ctl.sh start');
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Protecting all DNS', null, { timeout: 20000 });
        await run('sh /data/adb/modules/unbound-dns/ctl.sh settings-apply NETWORK_FALLBACK=0');
        fs.writeFileSync(path.join(STATE, 'start-fails'), '1000\n');
        process.kill(Number(fs.readFileSync(path.join(env.UNBOUND_DATA, 'run/unbound.pid'), 'utf8')));
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'DNS blocked', null, { timeout: 20000 });
        check('fail closed: status says DNS is blocked', true);
        check('fail closed: sub text', (await page.textContent('#status-sub')).includes("falling back to the network's DNS is off"), await page.textContent('#status-sub'));
        check('fail closed: red dot', await page.isVisible('#status-dot.bad'));
        check('fail closed: the module says IPv6 DNS is blocked', await page.waitForFunction(
          () => /IPv6 DNS\s*Blocked/.test(document.getElementById('stats').textContent), null, { timeout: 15000 },
        ).then(() => true, () => false), fs.readFileSync(path.join(env.UNBOUND_DATA, 'run/redirect.v6'), 'utf8').trim());
        await shot(page, 'dns-blocked-light', page.locator('#status-text'));
        if (SHOTS) {
          await page.emulateMedia({ colorScheme: 'dark' });
          await shot(page, 'dns-blocked-dark', page.locator('#status-text'));
          await page.emulateMedia({ colorScheme: 'light' });
        }
        await page.click('#net-details summary');
        await page.waitForFunction(() => document.getElementById('net-kv').textContent.includes('DNS is blocked until Unbound runs'), null, { timeout: 15000 });
        check('fail closed: Network card says DNS is blocked', true);
        await page.click('#net-details summary');
        check('fail closed: IPv6 tile reads Blocked', /IPv6 DNS\s*Blocked/.test(await page.textContent('#stats')), await page.textContent('#stats'));
        check('fail closed: a notice says why IPv6 DNS is blocked', (await page.textContent('#warnings')).includes('so IPv6 DNS is blocked'), await page.textContent('#warnings'));
        check('fail closed: the Network card\'s line says DNS is blocked', await page.waitForFunction(
          () => document.getElementById('net-line').textContent.endsWith('DNS blocked: Unbound is not running'), null, { timeout: 6000 },
        ).then(() => true, () => false), await page.textContent('#net-line'));
        // A start with falling back still off: the redirect is there before
        // Unbound answers, so lookups fail meanwhile. Not "Protecting".
        fs.rmSync(path.join(STATE, 'start-fails'), { force: true });
        fs.writeFileSync(path.join(STATE, 'start-delay'), '10\n');
        await run('sh /data/adb/modules/unbound-dns/ctl.sh restart');
        check('fail closed: a start says so, not "Protecting all DNS"', await page.waitForFunction(
          () => document.getElementById('status-text').textContent === 'Starting', null, { timeout: 8000 },
        ).then(() => true, () => false), await page.textContent('#status-text'));
        check('fail closed: a start: lookups fail until it answers', (await page.textContent('#status-sub')).includes('lookups fail until it answers'), await page.textContent('#status-sub'));
        check('fail closed: a start: the Network card\'s line', await page.waitForFunction(
          () => document.getElementById('net-line').textContent.endsWith('DNS blocked: Unbound is starting'), null, { timeout: 6000 },
        ).then(() => true, () => false), await page.textContent('#net-line'));
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Protecting all DNS', null, { timeout: 30000 });
        check('fail closed: protecting once Unbound answers', true);
        fs.rmSync(path.join(STATE, 'start-delay'), { force: true });
        await run('sh /data/adb/modules/unbound-dns/ctl.sh settings-apply NETWORK_FALLBACK=1');
        fs.rmSync(path.join(STATE, 'start-fails'), { force: true });
        fs.rmSync(path.join(STATE, 'ip6tables.nonat'), { force: true });
        // The page already says "Protecting all DNS": wait for the restarted
        // Unbound itself (a new pid), then for the page.
        const pidFile = path.join(env.UNBOUND_DATA, 'run/unbound.pid');
        const readPid = () => { try { return fs.readFileSync(pidFile, 'utf8').trim(); } catch { return ''; } };
        const pidBefore = readPid();
        await run('sh /data/adb/modules/unbound-dns/ctl.sh restart');
        for (let t = 0; t < 400 && [ '', pidBefore ].includes(readPid()); t++) await new Promise((r) => setTimeout(r, 100));
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Protecting all DNS', null, { timeout: 40000 });
        check('fail closed: protecting again after restoring', ![ '', pidBefore ].includes(readPid()), readPid());

        // Falling back on, Unbound down and its redirect still there (until
        // the supervisor's next pass, or left by a supervisor that died): the
        // page says what it always did, not that DNS is blocked.
        fs.writeFileSync(path.join(STATE, 'start-fails'), '1000\n');
        process.kill(Number(fs.readFileSync(path.join(env.UNBOUND_DATA, 'run/unbound.pid'), 'utf8')));
        statusPatch = { redirect_active: true };
        const asBefore = await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Starting… / not running', null, { timeout: 20000 }).then(() => true, () => false);
        check('falling back on, redirect left: not "DNS blocked"', asBefore, await page.textContent('#status-text'));
        check('falling back on, redirect left: apps use the network\'s DNS', (await page.textContent('#status-sub')).includes('Apps use the network\'s DNS while Unbound is down.'), await page.textContent('#status-sub'));
        await page.click('#net-details summary');
        const netAsBefore = await page.waitForFunction(() => document.getElementById('net-kv').textContent.includes('nothing: Unbound is not running'), null, { timeout: 15000 }).then(() => true, () => false);
        check('falling back on, redirect left: Network card as before', netAsBefore, await page.textContent('#net-kv'));
        await page.click('#net-details summary');
        statusPatch = null;
        fs.rmSync(path.join(STATE, 'start-fails'), { force: true });
        await run('sh /data/adb/modules/unbound-dns/ctl.sh restart');
        await page.waitForFunction(() => document.getElementById('status-text').textContent === 'Protecting all DNS', null, { timeout: 40000 });
        check('falling back on: protecting again', true);

        // Names from the data directory are rendered as text, never HTML.
        const sources = path.join(env.UNBOUND_DATA, 'lists/sources.list');
        fs.appendFileSync(sources, 'aaaaaaaaaaaa\t0\t<img src=x onerror="window.__pwned=1">\thttps://evil.example/x\n');
        await page.reload();
        await page.waitForFunction(() => document.getElementById('sources').textContent.includes('<img'), null, { timeout: 10000 });
        check('html in names is not executed', !(await page.evaluate(() => window.__pwned)));
        check('html in names is not parsed', (await page.$$('#sources img')).length === 0);

        // Two-step remove.
        const btn = page.locator('button[aria-label^="Remove <img"]');
        await btn.click();
        check('remove asks first', (await btn.textContent()) === 'Remove?');
        await shot(page, `webui-remove-${scheme}`, btn);
        await btn.click();
        await page.waitForFunction(() => !document.getElementById('sources').textContent.includes('<img'), null, { timeout: 10000 });
        check('list removed after confirm', true);

        await page.click('#log-details summary');
        await page.waitForFunction(() => document.getElementById('log').textContent.includes('lists: added'), null, { timeout: 10000 });
        check('log shows module log', true);
        await page.click('[data-log="diag"]');
        await page.waitForFunction(() => document.getElementById('log').textContent.includes('Unbound DNS module diagnostics'), null, { timeout: 15000 });
        check('diagnostics shown', (await page.textContent('#log')).includes('== redirect rules'));
        await shot(page, `webui-log-${scheme}`, page.locator('#log-details'));
        await page.click('#log-details summary');

        // My blocklist.
        await page.fill('#own-input', '*.Tracker.Example.net');
        await page.press('#own-input', 'Enter');
        await page.waitForFunction(() => document.getElementById('own').textContent.includes('tracker.example.net'), null, { timeout: 10000 });
        check('own blocklist entry added', true);
        check('own block command quoted', executed.some((c) => c.endsWith("'block-add' '*.Tracker.Example.net'")));
        await page.fill('#own-input', 'ads*.example.com');
        await page.press('#own-input', 'Enter');
        await page.waitForFunction(() => document.getElementById('toast').textContent.includes('partial patterns'), null, { timeout: 10000 });
        check('partial wildcard rejected with explanation', true);
      } else {
        await page.waitForFunction(() => document.getElementById('sources').textContent.includes('HaGeZi Pro'), null, { timeout: 20000 });
      }

      const overflow = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth);
      check(`no horizontal scroll (${scheme})`, !overflow);
      if (SHOTS) {
        fs.mkdirSync(SHOTS, { recursive: true });
        await page.evaluate(() => scrollTo(0, 0));
        await page.waitForTimeout(400); // let transitions settle
        await page.screenshot({ path: path.join(SHOTS, `webui-${scheme}.png`), fullPage: true });
      }

      // Settings page.
      await page.click('#settings-link');
      await page.waitForFunction(() => document.querySelector('input[name=RESOLVER]:checked') !== null, null, { timeout: 15000 });
      const data = env.UNBOUND_DATA;
      const clearToast = () => page.evaluate(() => { document.getElementById('toast').textContent = ''; });
      const settingsFile = () => (fs.existsSync(path.join(data, 'settings.conf')) ? fs.readFileSync(path.join(data, 'settings.conf'), 'utf8') : '');
      // Every card stands apart from the next, as on the main page.
      const gaps = await page.evaluate(() => {
        const cards = [...document.querySelectorAll('main .card')].filter((c) => c.offsetParent !== null);
        return cards.slice(1).map((c, i) => Math.round(c.getBoundingClientRect().top - cards[i].getBoundingClientRect().bottom));
      });
      check(`settings: the fall-back switch says DNS fails while Unbound is down (${scheme})`,
        (await page.textContent('main')).includes('Off: DNS fails instead, also while Unbound is not running.'));
      check(`settings cards spaced apart (${scheme})`, gaps.length > 4 && gaps.every((g) => g >= 12), JSON.stringify(gaps));
      if (scheme === 'light') {
        check('settings page loads current resolver', (await page.inputValue('input[name=RESOLVER]:checked')) === 'recursive');
        check('apply bar hidden without changes', await page.isHidden('#apply-bar'));
        check('falling back to the network\'s DNS is on by default', await page.isChecked('input[name=NETWORK_FALLBACK]'));
        check('hide server name off by default', !(await page.isChecked('input[name=HIDE_SNI]')));
        check('hide server name unavailable with recursive', await page.isDisabled('input[name=HIDE_SNI]'));
        await page.check('input[name=RESOLVER][value=quad9]');
        check('apply bar appears on change', await page.isVisible('#apply-bar'));
        check('hide server name available with an encrypted resolver', await page.isEnabled('input[name=HIDE_SNI]'));
        await shot(page, `settings-apply-${scheme}`);
        // Settings apply with a reload: Unbound keeps running, and its cache.
        const ubPid = () => fs.readFileSync(path.join(STATE, 'unbound.pid'), 'utf8').trim();
        let pidBefore = ubPid();
        await page.evaluate(() => {
          const b = document.getElementById('busy-text');
          window.busyTexts = [];
          new MutationObserver(() => window.busyTexts.push(b.textContent)).observe(b, { childList: true, characterData: true, subtree: true });
        });
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('quad9 applied', settingsFile().includes('RESOLVER=quad9'));
        check('quad9 rendered', fs.readFileSync(path.join(data, 'options.conf'), 'utf8').includes('9.9.9.9@853#dns.quad9.net'));
        check('applies without restarting Unbound', ubPid() === pidBefore);
        check('says applying', (await page.evaluate(() => window.busyTexts)).includes('Applying…'));

        // Notifications: only the supervisor reads the setting, so it is
        // saved without touching Unbound.
        check('notifications are on by default', await page.isChecked('input[name=NOTIFY]'));
        pidBefore = ubPid();
        await page.evaluate(() => { window.busyTexts = []; });
        await page.uncheck('input[name=NOTIFY]');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('notifications turned off', settingsFile().includes('NOTIFY=0'));
        check('says saving, not restarting', (await page.evaluate(() => window.busyTexts)).includes('Saving…'));
        check('Unbound not restarted for it', ubPid() === pidBefore);
        await page.check('input[name=NOTIFY]');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('notifications back on', !settingsFile().includes('NOTIFY='));

        // Keeping the cache across restarts: read by the module, not Unbound,
        // so it too is saved without touching Unbound.
        check('keep the cache is on by default', await page.isChecked('input[name=CACHE_KEEP]'));
        pidBefore = ubPid();
        await page.evaluate(() => { window.busyTexts = []; });
        await page.uncheck('input[name=CACHE_KEEP]');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('keep the cache turned off', settingsFile().includes('CACHE_KEEP=0'));
        check('says saving for it', (await page.evaluate(() => window.busyTexts)).includes('Saving…'));
        check('Unbound untouched for it', ubPid() === pidBefore);
        await page.check('input[name=CACHE_KEEP]');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('keep the cache back on', !settingsFile().includes('CACHE_KEEP='));

        // Local names: read by the supervisor, so it too is saved without
        // touching Unbound.
        check('local names switch is on by default', await page.isChecked('input[name=LOCAL_NAMES]'));
        check('local names switch labelled', (await page.textContent('label.toggle:has(input[name=LOCAL_NAMES])')).includes('Ask the network for local names'));
        check('local names blurb', (await page.textContent('label.toggle:has(input[name=LOCAL_NAMES])')).includes("Names like printer.lan or nas.home.arpa go to your Wi-Fi's own DNS server, as they would without this module. Only names that can't exist on the internet."));
        pidBefore = ubPid();
        await page.evaluate(() => { window.busyTexts = []; });
        await page.uncheck('input[name=LOCAL_NAMES]');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('local names turned off', settingsFile().includes('LOCAL_NAMES=0'));
        check('says saving for local names', (await page.evaluate(() => window.busyTexts)).includes('Saving…'));
        check('Unbound untouched for local names', ubPid() === pidBefore);
        await page.check('input[name=LOCAL_NAMES]');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('local names back on', !settingsFile().includes('LOCAL_NAMES='));

        // Apps' own encrypted DNS: in options.conf, so it applies with a reload.
        const optionsFile = () => fs.readFileSync(path.join(env.UNBOUND_DATA, 'options.conf'), 'utf8');
        const dohLabel = 'label.toggle:has(input[name=BLOCK_DOH])';
        check('apps\' own encrypted DNS: switch on by default', await page.isChecked('input[name=BLOCK_DOH]'));
        check('apps\' own encrypted DNS: labelled', (await page.textContent(dohLabel)).includes('Stop apps using their own encrypted DNS'));
        check('apps\' own encrypted DNS: says what still gets past', (await page.textContent(dohLabel)).includes('Apps that reach such a server by its address still get past.'));
        check('apps\' own encrypted DNS: on in options.conf', optionsFile().includes('local-zone: "dns.google." always_nxdomain'));
        await page.evaluate(() => { window.busyTexts = []; });
        await page.uncheck('input[name=BLOCK_DOH]');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('apps\' own encrypted DNS: turned off', settingsFile().includes('BLOCK_DOH=0'));
        check('apps\' own encrypted DNS: says applying', (await page.evaluate(() => window.busyTexts)).includes('Applying…'));
        check('apps\' own encrypted DNS: off in options.conf', !optionsFile().includes('dns.google'));
        await page.check('input[name=BLOCK_DOH]');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('apps\' own encrypted DNS: back on', !settingsFile().includes('BLOCK_DOH=') && optionsFile().includes('local-zone: "dns.google." always_nxdomain'));

        // Falling back to the network's DNS: read by the supervisor, so it
        // too is saved without touching Unbound.
        pidBefore = ubPid();
        await page.evaluate(() => { window.busyTexts = []; });
        await page.uncheck('input[name=NETWORK_FALLBACK]');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('falling back turned off', settingsFile().includes('NETWORK_FALLBACK=0'));
        check('says saving for falling back', (await page.evaluate(() => window.busyTexts)).includes('Saving…'));
        check('Unbound untouched for falling back', ubPid() === pidBefore);
        await page.check('input[name=NETWORK_FALLBACK]');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('falling back on again', !settingsFile().includes('NETWORK_FALLBACK='));

        await page.check('input[name=RESOLVER][value=custom]');
        check('custom server box shown', await page.isVisible('#forwarders'));
        await page.fill('#forwarders', '1.2.3.4');
        await page.click('#apply-btn');
        await page.waitForSelector('#apply-error:not([hidden])', { timeout: 15000 });
        check('server without TLS name rejected', (await page.textContent('#apply-error')).includes('invalid server'));
        await shot(page, `settings-error-${scheme}`, page.locator('#apply-error'));
        check('rejected change not saved', settingsFile().includes('RESOLVER=quad9'));
        await page.check('input[name=RESOLVER][value=custom]');
        await page.fill('#forwarders', '9.9.9.9 dns.quad9.net\n2620:fe::fe dns.quad9.net');
        await clearToast();
        await page.click('#apply-btn');
        await page.waitForFunction(() => document.getElementById('toast').textContent === 'Applied', null, { timeout: 30000 });
        check('custom servers stored', fs.readFileSync(path.join(data, 'forwarders.list'), 'utf8') === '9.9.9.9#dns.quad9.net\n2620:fe::fe#dns.quad9.net\n');

        await page.uncheck('input[name=DNSSEC]');
        check('dnssec-off warning shown', await page.isVisible('#dnssec-off-warning'));
        check('permissive disabled without validation', await page.isDisabled('input[name=DNSSEC_PERMISSIVE]'));
        await page.click('#discard-btn');
        check('discard restores the form', await page.isChecked('input[name=DNSSEC]'));

        await page.click('#advanced summary');
        await page.waitForFunction(() => document.getElementById('custom-conf').value.includes('Your own Unbound settings'), null, { timeout: 10000 });
        const customBefore = fs.readFileSync(path.join(data, 'custom.conf'), 'utf8');
        slowCustomGet = true;
        await page.fill('#custom-conf', 'server:\n    BROKEN: yes\n');
        await page.click('#custom-save');
        await page.waitForSelector('#apply-error:not([hidden])', { timeout: 40000 });
        check('broken custom.conf rolled back', (await page.textContent('#apply-error')).includes('previous settings are back'));
        check('custom.conf file restored', fs.readFileSync(path.join(data, 'custom.conf'), 'utf8') === customBefore);

        // A desktop guide's settings that undo the sandbox: refused, file
        // untouched, and the draft stays in the editor to be corrected.
        const draft = 'server:\n    username: ""\n    chroot: ""\n';
        // The restored file is already in the editor when the overlay goes
        // away: a draft typed right after is not overwritten by a late re-read.
        await page.waitForSelector('#busy', { state: 'hidden' });
        check('rolled-back custom.conf shown in the editor', (await page.inputValue('#custom-conf')).trim() === customBefore.trim());
        await page.fill('#custom-conf', draft);
        await page.waitForTimeout(3000);
        check('draft typed after a rollback survives', (await page.inputValue('#custom-conf')) === draft);
        await page.click('#custom-save');
        await page.waitForFunction(() => document.getElementById('apply-error').textContent.includes('may not set'), null, { timeout: 20000 });
        check('sandbox options refused', (await page.textContent('#apply-error')).includes('username, chroot'));
        check('refused custom.conf not written', fs.readFileSync(path.join(data, 'custom.conf'), 'utf8') === customBefore);
        check('refused draft kept in the editor', (await page.inputValue('#custom-conf')) === draft);
        await shot(page, `custom-refused-${scheme}`, page.locator('#apply-error'));
        slowCustomGet = false;

        await clearToast();
        await page.click('#anchor-update');
        await page.waitForFunction(() => document.getElementById('toast').textContent.includes('up to date'), null, { timeout: 20000 });
        check('trust anchor check', true);
        check('anchor keys listed', (await page.textContent('#anchor-status')).includes('20326'));

        const restore = page.locator('button[aria-label="Restore all defaults"]');
        await restore.click();
        check('restore asks first', (await restore.textContent()) === 'Tap again to restore');
        await clearToast();
        await restore.click();
        await page.waitForFunction(() => document.getElementById('toast').textContent.includes('defaults'), null, { timeout: 30000 });
        check('defaults restored', !settingsFile().includes('RESOLVER='));
      }
      const overflowS = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth);
      check(`settings: no horizontal scroll (${scheme})`, !overflowS);
      if (SHOTS) {
        await page.evaluate(() => scrollTo(0, 0));
        await page.waitForTimeout(400); // let transitions settle
        await page.screenshot({ path: path.join(SHOTS, `settings-${scheme}.png`), fullPage: true });
      }
      await page.click('#back-link');
      await page.waitForSelector('#status-text');

      // The Blocked tile with recording off: a link that says to turn it on.
      await page.waitForFunction(() => /Blocked/.test(document.getElementById('stats').textContent), null, { timeout: 15000 }).catch(() => {});
      const tileOff = page.locator('#stats a[href="blocked.html"]');
      check(`blocked tile: asks to turn recording on (${scheme})`, (await tileOff.count()) === 1
        && (await tileOff.textContent()).trim() === 'Turn on recording', await page.textContent('#stats'));
      await shot(page, `blocked-tile-off-${scheme}`);
      // Blocked lookups page.
      await page.click('#blocked-link');
      await page.waitForSelector('#blocked-switch');
      check(`blocked: heading (${scheme})`, (await page.textContent('h1')).trim() === 'Blocked lookups');
      check(`blocked: blurb (${scheme})`, (await page.textContent('main')).includes(
        "Off by default. While on, every blocked lookup is written to the phone's storage: a little more wear and battery, and a record of the blocked names this phone looked up, kept until you clear it. It can't tell which app asked."));
      await page.waitForFunction(() => document.getElementById('blocked-empty').textContent.trim() !== '', null, { timeout: 15000 }).catch(() => {});
      check(`blocked: switch off at first (${scheme})`, !(await page.isChecked('#blocked-switch')));
      check(`blocked: off message (${scheme})`, (await page.textContent('#blocked-empty')).trim() === 'Recording is off.', await page.textContent('#blocked-empty'));
      await shot(page, `blocked-off-${scheme}`);
      await clearToast();
      fs.writeFileSync(path.join(STATE, 'set-option-fails'), '');
      await page.click('label.toggle:has(#blocked-switch)');
      await page.waitForFunction(() => document.getElementById('blocked-empty').textContent.trim() === 'Nothing blocked yet.', null, { timeout: 15000 }).catch(() => {});
      // Unbound refuses the change: the switch is saved but not applied.
      await page.waitForFunction(() => document.getElementById('toast').textContent === 'Saved; used when Unbound starts', null, { timeout: 5000 }).catch(() => {});
      fs.rmSync(path.join(STATE, 'set-option-fails'), { force: true });
      check(`blocked: saved-only toast (${scheme})`, (await page.textContent('#toast')) === 'Saved; used when Unbound starts', await page.textContent('#toast'));
      check(`blocked: recording on (${scheme})`, settingsFile().includes('LOG_BLOCKED=1'), settingsFile());
      check(`blocked: nothing yet (${scheme})`, (await page.textContent('#blocked-empty')).trim() === 'Nothing blocked yet.', await page.textContent('#blocked-empty'));
      const blk = (t, zone, name) => `Dec 07 ${t} unbound[4242:0] info: ${zone}. always_nxdomain 127.0.0.1@41234 ${name}. A IN\n`;
      fs.appendFileSync(path.join(data, 'log/unbound.log'),
        blk('12:04:29', 'ads.example.com', 'ads.example.com') + blk('12:04:30', 'ads.example.com', 'ads.example.com')
        + blk('12:04:31', 'tracker.net', 'x.tracker.net'));
      await page.waitForFunction(() => document.getElementById('blocked-list').textContent.includes('x.tracker.net'), null, { timeout: 15000 }).catch(() => {});
      const rows = (await page.textContent('#blocked-list')).replace(/\s+/g, ' ');
      check(`blocked: newest first (${scheme})`, rows.indexOf('x.tracker.net') >= 0 && rows.indexOf('x.tracker.net') < rows.indexOf('ads.example.com'), rows);
      check(`blocked: caught by zone (${scheme})`, rows.includes('caught by tracker.net') && !rows.includes('caught by ads.example.com'), rows);
      check(`blocked: count (${scheme})`, rows.includes('×2'), rows);
      check(`blocked: summary (${scheme})`, (await page.textContent('#blocked-summary')).trim().startsWith('3 blocked since'), await page.textContent('#blocked-summary'));
      await shot(page, `blocked-list-${scheme}`);
      // The main page's Blocked tile shows the same total, and opens this page.
      await page.click('#back-link');
      await page.waitForSelector('#status-text');
      await page.waitForFunction(() => (document.getElementById('blocked-tile-count') || {}).textContent === '3', null, { timeout: 15000 }).catch(() => {});
      check(`blocked tile: the total (${scheme})`, (await page.locator('#blocked-tile-count').count()) === 1
        && (await page.textContent('#blocked-tile-count')) === '3'
        && (await page.textContent('#blocked-tile')).includes('since'), await page.textContent('#stats'));
      await shot(page, `blocked-tile-${scheme}`);
      await page.click('#stats a[href="blocked.html"]');
      await page.waitForSelector('#blocked-switch');
      await page.waitForFunction(() => document.getElementById('blocked-list').textContent.includes('x.tracker.net'), null, { timeout: 15000 }).catch(() => {});
      const clr = page.locator('button[aria-label="Clear"]');
      await clr.click();
      check(`blocked: clear asks first (${scheme})`, (await clr.textContent()) === 'Tap again to clear');
      await clr.click();
      await page.waitForFunction(() => document.getElementById('blocked-list').children.length === 0, null, { timeout: 15000 }).catch(() => {});
      check(`blocked: cleared (${scheme})`, (await page.locator('#blocked-list').locator('li').count()) === 0
        && (await page.textContent('#blocked-empty')).trim() === 'Nothing blocked yet.');
      await page.click('label.toggle:has(#blocked-switch)');
      await page.waitForFunction(() => document.getElementById('blocked-empty').textContent.trim() === 'Recording is off.', null, { timeout: 15000 }).catch(() => {});
      check(`blocked: recording off (${scheme})`, !settingsFile().includes('LOG_BLOCKED'), settingsFile());
      const overflowB = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth);
      check(`blocked: no horizontal scroll (${scheme})`, !overflowB);
      await page.click('#back-link');
      await page.waitForSelector('#status-text');
      // Apps without blocking: a page of its own, from Settings. Light: the
      // manager knows the apps' names; dark: it does not.
      const named = scheme === 'light';
      const appsList = () => { try { return fs.readFileSync(path.join(data, 'lists/apps.list'), 'utf8').trim(); } catch { return ''; } };
      await page.goto('file://' + path.join(MOD, 'webroot/settings.html'));
      await page.waitForFunction(() => /None/.test(document.getElementById('apps-count').textContent), null, { timeout: 15000 }).catch(() => {});
      check(`apps: none in Settings (${scheme})`, /None/.test(await page.textContent('#apps-count')), await page.textContent('#apps-count'));
      await page.click('#apps-link');
      await page.waitForSelector('#apps-list li');
      const appRows = async () => (await page.locator('#apps-list li').allTextContents()).map((t) => t.replace(/\s+/g, ' ').trim());
      check(`apps: yours, not Android's own (${scheme})`, (await appRows()).join('|')
        === (named ? 'Fun <b>Game</b>com.game.fun|My Bankcom.bank.app' : 'com.bank.app|com.game.fun'), (await appRows()).join('|'));
      check(`apps: says they still use Unbound (${scheme})`, (await page.textContent('main')).includes('Their lookups still go through Unbound'));
      check(`apps: says answers are shared (${scheme})`, (await page.textContent('main')).includes('Android shares answers between apps'));
      check(`apps: no Android version note (${scheme})`, await page.isHidden('#apps-old'));
      await page.fill('#apps-search', named ? 'bank' : 'BANK');
      check(`apps: search (${scheme})`, (await page.locator('#apps-list li').count()) === 1 && (await appRows())[0].includes('com.bank.app'), (await appRows()).join('|'));
      await page.fill('#apps-search', 'zzz');
      check(`apps: nothing found (${scheme})`, (await page.textContent('#apps-empty')).trim() === 'No app matches.' && await page.isVisible('#apps-empty'));
      await page.fill('#apps-search', '');
      const sw = (pkg) => page.locator(`#apps-list li:has-text("${pkg}") input`);
      const waitToast = (t) => page.waitForFunction((x) => document.getElementById('toast').textContent === x, t, { timeout: 30000 }).then(() => true, () => false);
      await page.evaluate(() => { document.getElementById('toast').textContent = ''; });
      await sw('com.bank.app').check();
      const appRule = (uid) => { try { return fs.readFileSync(path.join(STATE, 'approute.4'), 'utf8').split('\n').includes(String(uid)); } catch { return false; } };
      check(`apps: chosen, applied (${scheme})`, await waitToast('Applied') && appRule(10200), await page.textContent('#toast'));
      check(`apps: chosen: in the list (${scheme})`, appsList() === 'com.bank.app', appsList());
      await shot(page, `apps-${scheme}`);
      await page.check('#apps-system');
      check(`apps: system apps on request (${scheme})`, (await appRows()).some((r) => r.includes('com.android.browser')), (await appRows()).join('|'));
      // One uninstalled meanwhile is still shown, to be taken off the list.
      fs.appendFileSync(path.join(data, 'lists/apps.list'), 'com.gone.app\n');
      await page.goto('file://' + path.join(MOD, 'webroot/apps.html'));
      await page.waitForSelector('#apps-list li');
      const rows1 = await appRows();
      check(`apps: chosen ones first (${scheme})`, rows1.slice(0, 2).join('|').includes('com.bank.app') && rows1.slice(0, 2).join('|').includes('com.gone.app'), rows1.join('|'));
      check(`apps: an uninstalled one says so (${scheme})`, rows1.some((r) => r.includes('com.gone.app') && r.includes('Not installed')), rows1.join('|'));
      await page.evaluate(() => { document.getElementById('toast').textContent = ''; });
      await sw('com.gone.app').uncheck();
      await waitToast('Applied');
      check(`apps: the uninstalled one taken off (${scheme})`, appsList() === 'com.bank.app', appsList());
      // Refused (gone between the list and the tap): the switch goes back.
      fs.rmSync(path.join(tmp, 'userde/0/com.game.fun'), { recursive: true });
      await sw('com.game.fun').check({ force: true }).catch(() => {});
      check(`apps: refused: says why (${scheme})`, await waitToast('com.game.fun is not installed'), await page.textContent('#toast'));
      check(`apps: refused: switch back (${scheme})`, !(await sw('com.game.fun').isChecked()));
      fs.mkdirSync(path.join(tmp, 'userde/0/com.game.fun')); own(path.join(tmp, 'userde/0/com.game.fun'), 10201);
      check(`apps: no horizontal scroll (${scheme})`, !(await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth)));
      await page.click('#back-link');
      await page.waitForFunction(() => /^1 app/.test(document.getElementById('apps-count').textContent), null, { timeout: 15000 }).catch(() => {});
      check(`apps: one in Settings (${scheme})`, /^1 app/.test(await page.textContent('#apps-count')), await page.textContent('#apps-count'));
      if (named) await shot(page, 'settings-apps-light', page.locator('#apps-link'));
      // A search while a change is under way draws the rows anew: they show
      // the state it ends in.
      await page.goto('file://' + path.join(MOD, 'webroot/apps.html'));
      await page.waitForSelector('#apps-list li');
      await page.evaluate(() => { document.getElementById('toast').textContent = ''; });
      await sw('com.bank.app').uncheck();
      await page.fill('#apps-search', 'bank');
      check(`apps: searched while applying: shown as asked (${scheme})`, !(await sw('com.bank.app').isChecked()));
      await waitToast('Applied');
      check(`apps: searched while applying: right in the end (${scheme})`, !(await sw('com.bank.app').isChecked()) && await sw('com.bank.app').isEnabled() && appsList() === '', appsList());
      fs.writeFileSync(path.join(data, 'lists/apps.list'), '');
      // Before Android 11, lookups cannot be told apart by app.
      if (named) {
        fs.writeFileSync(path.join(STATE, 'sdk'), '29\n');
        await page.goto('file://' + path.join(MOD, 'webroot/apps.html'));
        await page.waitForSelector('#apps-list li');
        check('apps: Android 10: says it may have no effect', await page.isVisible('#apps-old'));
        fs.rmSync(path.join(STATE, 'sdk'));
        // A kernel that cannot do it; one yes is remembered until a start.
        fs.writeFileSync(path.join(STATE, 'approute.old'), '');
        fs.rmSync(path.join(data, 'run/apps.kernel'), { force: true });
        await page.goto('file://' + path.join(MOD, 'webroot/apps.html'));
        await page.waitForSelector('#apps-list li');
        check('apps: old kernel: says no app can be left out', await page.isVisible('#apps-unsupported') && await page.isHidden('#apps-old'));
        check('apps: old kernel: switches off', await sw('com.bank.app').isDisabled());
        fs.rmSync(path.join(STATE, 'approute.old'));
      }

      // Backup and restore, in Settings.
      const DL = path.join(tmp, 'Download');
      fs.rmSync(DL, { recursive: true, force: true }); fs.mkdirSync(DL);
      const allowed = () => fs.readFileSync(path.join(data, 'lists/allow.list'), 'utf8').trim().split('\n').filter(Boolean).length;
      const val = (n) => page.evaluate((k) => document.querySelector(`[name="${k}"]`).value, n);
      const ctlSet = (...a) => run(`sh /data/adb/modules/unbound-dns/ctl.sh ${a.map((x) => `'${x}'`).join(' ')}`);
      await ctlSet('settings-apply', 'CACHE_MIN_TTL=120', 'RESOLVER=custom', 'FORWARDERS=45.90.28.0#abc123.dns.nextdns.io');
      await ctlSet('allow-add', 'kept.example.com');
      const nAllowed = allowed();
      await page.goto('file://' + path.join(MOD, 'webroot/settings.html'));
      await page.waitForFunction(() => document.getElementById('backups-empty').textContent.trim() === 'No backups in Download.', null, { timeout: 15000 }).catch(() => {});
      check(`backup: none yet (${scheme})`, (await page.textContent('#backups-empty')).trim() === 'No backups in Download.', await page.textContent('#backups-empty'));
      check(`backup: says it is not encrypted (${scheme})`, (await page.textContent('#backup-card')).includes("isn't encrypted"));
      await page.click('#backup-save');
      check(`backup: saved (${scheme})`, await waitToast('Saved to Download'), await page.textContent('#toast'));
      await page.waitForSelector('#backups li');
      const [bfile] = fs.readdirSync(DL);
      check(`backup: listed (${scheme})`, (await page.textContent('#backups')).includes(bfile), await page.textContent('#backups'));
      // custom.conf from a file any app could have written: its lines are shown.
      const cfile = 'unbound-dns-backup-custom.txt';
      fs.writeFileSync(path.join(DL, cfile), `unbound-dns-backup 1\n[custom.conf]\n${Buffer.from('server:\n  # mine\n  version: "<img src=x onerror=alert(1)>"\n').toString('base64')}\n[end]\n`);
      await page.goto('file://' + path.join(MOD, 'webroot/settings.html'));
      await page.waitForSelector(`#backups li:has-text("${cfile}") button`);
      await page.click(`#backups li:has-text("${cfile}") button`);
      await page.waitForSelector('#backups .backup-custom');
      check(`backup: custom.conf's lines shown (${scheme})`, (await page.textContent('#backups .backup-custom')) === 'server:\nversion: "<img src=x onerror=alert(1)>"', await page.textContent('#backups .backup-custom'));
      await shot(page, `backup-custom-${scheme}`, page.locator('#backup-card'));
      fs.rmSync(path.join(DL, cfile));
      // Something else chosen since, and a line in the file nobody can use.
      await ctlSet('settings-apply', 'CACHE_MIN_TTL=0', 'RESOLVER=quad9');
      await ctlSet('allow-remove', 'kept.example.com');
      const text = fs.readFileSync(path.join(DL, bfile), 'utf8');
      fs.writeFileSync(path.join(DL, bfile), text.replace('[apps]\n', '[apps]\n<img src=x onerror=alert(1)>\n'));
      await page.goto('file://' + path.join(MOD, 'webroot/settings.html'));
      await page.waitForSelector('#backups li button');
      await page.click('#backups li button');
      await page.waitForSelector('#backups .backup-info');
      const info = (await page.textContent('#backups .backup-info')).replace(/\s+/g, ' ');
      for (const w of ['Custom servers (encrypted)', '45.90.28.0#abc123.dns.nextdns.io', '1 app left out: not valid', `${nAllowed} allowed`]) {
        check(`backup: shown: ${w} (${scheme})`, info.includes(w), info);
      }
      await shot(page, `backup-${scheme}`, page.locator('#backups'));
      check(`backup: no horizontal scroll (${scheme})`, !(await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth)));
      const rst = page.locator('#backups button:has-text("Restore")');
      await rst.click();
      check(`backup: restore asks first (${scheme})`, (await rst.count()) === 0
        && (await page.textContent('#backups')).includes('Tap again to replace'), await page.textContent('#backups'));
      check(`backup: nothing changed yet (${scheme})`, (await val('CACHE_MIN_TTL')) === '0');
      await page.click('#backups button:has-text("Tap again to replace")');
      check(`backup: restored (${scheme})`, await waitToast('Restored'), await page.textContent('#toast'));
      check(`backup: the form shows it (${scheme})`, (await val('CACHE_MIN_TTL')) === '120'
        && (await page.inputValue('#forwarders')).includes('45.90.28.0 abc123.dns.nextdns.io'));
      check(`backup: the allowlist too (${scheme})`, fs.readFileSync(path.join(data, 'lists/allow.list'), 'utf8').includes('kept.example.com'));
      await page.waitForFunction(() => !document.querySelector('#backups .backup-info'), null, { timeout: 15000 }).catch(() => {});
      check(`backup: closed again (${scheme})`, (await page.locator('#backups .backup-info').count()) === 0);
      // Swapped since it was shown: refused, said at the top.
      await page.click('#backups li button');
      await page.waitForSelector('#backups .backup-info');
      fs.appendFileSync(path.join(DL, bfile), '\n');
      await page.click('#backups button:has-text("Restore")');
      await page.click('#backups button:has-text("Tap again to replace")');
      await page.waitForSelector('#apply-error:not([hidden])', { timeout: 15000 }).catch(() => {});
      check(`backup: changed since shown: refused (${scheme})`, (await page.textContent('#apply-error')).includes('has changed since it was shown'), await page.textContent('#apply-error'));
      await ctlSet('settings-reset'); await ctlSet('allow-remove', 'kept.example.com');
      await page.goto('file://' + path.join(MOD, 'webroot/index.html'));
      await page.waitForSelector('#status-text');
      check(`no page errors (${scheme})`, errors.length === 0, errors.join('; '));
      // The exec path waits for a frame before its first call.
      await page.waitForFunction(() => window.__used.exec + window.__used.spawn > 0, null, { timeout: 10000 }).catch(() => {});
      const used = await page.evaluate(() => window.__used);
      if (scheme === 'light') {
        check('commands run through ksu.spawn when there is one', used.spawn > 0 && used.exec === 0, JSON.stringify(used));
        // spawn that cannot start falls back to exec (once); spawn that only
        // reports an error ends in a failure, not a hang.
        const fb = await page.evaluate(async () => {
          const orig = window.ksu.spawn;
          const before = window.__used.exec;
          window.ksu.spawn = () => { throw new Error('not here'); };
          let ok;
          try { ok = (await ctl('status')).includes('"running"'); } finally { window.ksu.spawn = orig; }
          return { ok, execs: window.__used.exec - before };
        });
        check('spawn that cannot start falls back to exec', fb.ok && fb.execs === 1, JSON.stringify(fb));
        const er = await page.evaluate(async () => {
          const orig = window.ksu.spawn;
          window.ksu.spawn = (cmd, args, opts, name) => {
            setTimeout(() => { const e = new Error('cannot run'); e.exitCode = 127; window[name].emit('error', e); });
          };
          try { await ctl('status'); return 'resolved'; } catch (e) { return e.message; } finally { window.ksu.spawn = orig; }
        });
        check('spawn error without exit fails', er === 'cannot run', er);
        // A status read slower than the 3 s poll: the next poll waits for
        // it, so reads never pile up.
        fs.writeFileSync(path.join(STATE, 'settings-delay'), '7\n');
        await page.waitForTimeout(4000);    // a read under way, if one was not already
        statusRuns.max = statusRuns.now;
        await page.waitForTimeout(10000);
        fs.rmSync(path.join(STATE, 'settings-delay'));
        check('slow status reads do not pile up', statusRuns.max <= 1, JSON.stringify(statusRuns));
      }
      else check('commands run through ksu.exec without spawn', used.exec > 0 && used.spawn === 0, JSON.stringify(used));
      await page.close();
    }
  } finally {
    await browser.close();
    await run(`sh /data/adb/modules/unbound-dns/ctl.sh stop`);
    daemon.kill();
    fs.rmSync(tmp, { recursive: true, force: true });
  }
  console.log(failures ? `webui: ${failures} failed` : 'webui: all passed');
  process.exit(failures ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
