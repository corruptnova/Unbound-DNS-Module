// The fake phone of the WebUI tests: the page runs in Chromium with a fake
// `ksu` that executes the real ctl.sh (against tests/stubs), so clicks go all
// the way through the control script. Each part (part-*.cjs) has a phone and
// a browser of its own; webui.test.cjs runs them side by side.
//
//   require('./harness.cjs')(async (t) => { ... })
//
// runs a part in the colour scheme named on the command line. Light: a
// manager with ksu.spawn that knows the apps' names (KernelSU); dark: one
// with only ksu.exec.
'use strict';

const { chromium } = require('playwright');
const { execFileSync, spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const REPO = path.resolve(__dirname, '../..');
const arg = (name) => (process.argv.includes(name) ? process.argv[process.argv.indexOf(name) + 1] : null);
const SHOTS = arg('--screenshots') ? path.resolve(arg('--screenshots')) : null;
const scheme = process.argv.includes('dark') ? 'dark' : 'light';
const CTL = 'sh /data/adb/modules/unbound-dns/ctl.sh';

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'unbound-webui-'));
const MOD = path.join(tmp, 'module');
const STATE = path.join(tmp, 'state');
const data = path.join(tmp, 'data');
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
fs.mkdirSync(path.join(tmp, 'Download'));

const shell = (() => {
  try { execFileSync('busybox', ['true']); return ['busybox', 'sh']; } catch { return ['sh']; }
})();
const env = {
  ...process.env,
  PATH: `${path.join(REPO, 'tests/stubs')}:${process.env.PATH}`,
  ASH_STANDALONE: '1',
  STUB_STATE: STATE,
  UNBOUND_MODDIR: MOD,
  UNBOUND_DATA: data,
  UNBOUND_APPDATA: path.join(tmp, 'appdata'),
  UNBOUND_USERDATA: path.join(tmp, 'userdata'),
  UNBOUND_USERDE: path.join(tmp, 'userde'),
  UNBOUND_DOWNLOAD: path.join(tmp, 'Download'),
  UNBOUND_NO_BUSYBOX_REEXEC: '1',
  UNBOUND_POLL: '1',
  UNBOUND_HEALTH: '1',
  UNBOUND_HEALTH_RETRY: '1',
  UNBOUND_HEALTH_LOOKS: '1',      // held off at the first look, as in ctl_lib.sh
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

const t = {
  scheme, SHOTS, MOD, STATE, data, tmp, own, env,
  executed: [],
  // Status reads running at once, now and at the most.
  statusRuns: { now: 0, max: 0 },
  running: 0, // commands under way
  // While set, the answer to commands that contain this comes 2 s late, as on
  // a slow phone or CI machine.
  slow: null,
  // While set, these fields replace the real ones in what "ctl.sh status"
  // answers: for a state the stubs do not hold still, such as Unbound gone and
  // its redirect not yet removed.
  statusPatch: null,
};

t.run = async (cmd) => {
  t.executed.push(cmd);
  const late = t.slow && cmd.includes(t.slow) ? 2000 : 0;
  const isStatus = /ctl\.sh '?status'?$/.test(cmd);
  if (isStatus) { t.statusRuns.now++; t.statusRuns.max = Math.max(t.statusRuns.max, t.statusRuns.now); }
  const real = cmd.split('/data/adb/modules/unbound-dns').join(MOD);
  t.running++;
  return new Promise((resolve) => {
    const p = spawn(shell[0], [...shell.slice(1), '-c', real], { env });
    let stdout = ''; let stderr = '';
    p.stdout.on('data', (d) => { stdout += d; });
    p.stderr.on('data', (d) => { stderr += d; });
    p.on('close', async (code) => {
      if (late) await new Promise((r) => setTimeout(r, late));
      t.running--;
      if (isStatus) t.statusRuns.now--;
      if (isStatus && t.statusPatch && code === 0) stdout = `${JSON.stringify({ ...JSON.parse(stdout), ...t.statusPatch })}\n`;
      resolve({ errno: code, stdout, stderr });
    });
  });
};
// ctl ARG...: run ctl.sh, not through the page.
t.ctl = (...a) => t.run(`${CTL} ${a.map((x) => `'${x}'`).join(' ')}`);

let failures = 0;
t.check = (name, ok, detail = '') => {
  if (ok) console.log(`ok   ${name}${scheme === 'dark' ? ' (dark)' : ''}`);
  else { failures++; console.log(`FAIL ${name} (${scheme}) ${detail}`); }
};

// file PATH...: a file of the module's data directory, '' when missing.
t.file = (...p) => { try { return fs.readFileSync(path.join(data, ...p), 'utf8'); } catch { return ''; } };
t.setState = (name, text) => fs.writeFileSync(path.join(STATE, name), text);
t.dropState = (name) => fs.rmSync(path.join(STATE, name), { recursive: true, force: true });

// Viewport screenshot of a state worth seeing (only with --screenshots),
// scrolled so TARGET is in view.
t.shot = async (name, target) => {
  if (!SHOTS) return;
  if (target) await t.page.locator(target).scrollIntoViewIfNeeded();
  await t.page.waitForTimeout(400); // let transitions settle
  await t.page.screenshot({ path: path.join(SHOTS, `${name}-${scheme}.png`) });
};

// open PATH: the WebUI anew at that page ("settings/dns"), as from the root
// manager: nothing of it in the history before.
t.open = async (p = '') => {
  await t.page.goto('about:blank');
  await t.page.goto(`file://${path.join(MOD, 'webroot/index.html')}${p && `#${p}`}`);
};
t.tab = (name) => t.page.click(`#tab-${name}`);
t.text = async (sel) => ((await t.page.textContent(sel)) || '').replace(/\s+/g, ' ').trim();
// until FN ARG: waits until FN(ARG) is true in the page; false after TIMEOUT.
t.until = (fn, a = null, timeout = 15000) => t.page.waitForFunction(fn, a, { timeout }).then(() => true, () => false);
t.is = (sel, text, timeout) => t.until(([s, x]) => ((document.querySelector(s) || {}).textContent || '').trim() === x, [sel, text], timeout);
t.has = (sel, text, timeout) => t.until(([s, x]) => ((document.querySelector(s) || {}).textContent || '').includes(x), [sel, text], timeout);
t.hasNot = (sel, text, timeout) => t.until(([s, x]) => !document.querySelector(s).textContent.includes(x), [sel, text], timeout);
// idle: until the page has read what it shows.
t.idle = async () => {
  for (let quiet = 0, n = 0; quiet < 4 && n < 200; n++) {
    await t.page.waitForTimeout(50);
    quiet = t.running ? 0 : quiet + 1;
  }
};
t.clearToast = () => t.page.evaluate(() => { document.getElementById('toast').textContent = ''; });
t.toast = (text, timeout = 30000) => t.is('#toast', text, timeout);
t.protecting = (timeout = 40000) => t.is('#status-text', 'Protecting all DNS', timeout);
t.noSideways = async (name) => t.check(`${name}: no horizontal scroll`,
  !(await t.page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth)));

function fakeManager(withSpawn) {
  window.__used = { exec: 0, spawn: 0 };
  window.ksu = {
    exec(cmd, opts, cb) {
      window.__used.exec++;
      window.__run(cmd).then((result) => window[cb](result.errno, result.stdout, result.stderr));
    },
  };
  if (!withSpawn) return;
  // KernelSU also tells the page about the phone's apps.
  window.ksu.listPackages = () => '[]';
  window.ksu.getPackagesInfo = (json) => JSON.stringify(JSON.parse(json).map((packageName) => ({
    packageName, appLabel: { 'com.bank.app': 'My Bank', 'com.game.fun': 'Fun <b>Game</b>' }[packageName] || packageName,
  })));
  // In the background, reported like KernelSU does: a "data" event per
  // output line, then "exit", then "error" after a failure.
  const lines = (text) => (text === '' ? [] : text.replace(/\n$/, '').split('\n'));
  window.ksu.spawn = (cmd, args, opts, childName) => {
    window.__used.spawn++;
    window.__run(cmd).then((result) => {
      const events = []; // each a function of the page's child process
      lines(result.stdout).forEach((line) => events.push((child) => child.stdout.emit('data', line)));
      lines(result.stderr).forEach((line) => events.push((child) => child.stderr.emit('data', line)));
      events.push((child) => child.emit('exit', result.errno));
      if (result.errno !== 0) {
        events.push((child) => {
          const error = new Error(result.stderr);
          error.exitCode = result.errno;
          child.emit('error', error);
        });
      }
      events.forEach((event, i) => setTimeout(() => {
        try { event(window[childName]); } catch (e) { /* gone after exit, as on KernelSU */ }
      }, i));
    });
  };
}

module.exports = (part) => (async () => {
  if (SHOTS) fs.mkdirSync(SHOTS, { recursive: true });
  const daemon = spawn(shell[0], [...shell.slice(1), path.join(MOD, 'ctl.sh'), 'daemon'], { env, stdio: 'ignore' });
  const browser = await chromium.launch();
  try {
    t.page = await browser.newPage({ viewport: { width: 390, height: 844 }, colorScheme: scheme });
    t.page.setDefaultTimeout(30000);
    const errors = [];
    t.page.on('pageerror', (e) => errors.push(e.message));
    await t.page.exposeFunction('__run', t.run);
    await t.page.addInitScript(fakeManager, scheme === 'light');
    await t.open();
    t.check('status shows protecting', await t.protecting(), await t.text('#status-text'));
    await part(t);
    t.check('no page errors', errors.length === 0, errors.join('; '));
    const used = await t.page.evaluate(() => window.__used);
    if (scheme === 'light') t.check('commands run through ksu.spawn when there is one', used.spawn > 0 && used.exec === 0, JSON.stringify(used));
    else t.check('commands run through ksu.exec without spawn', used.exec > 0 && used.spawn === 0, JSON.stringify(used));
  } catch (e) {
    failures++;
    console.log(`FAIL stopped: ${e.stack}`);
    if (SHOTS && t.page) await t.page.screenshot({ path: path.join(SHOTS, `FAILED-${path.basename(process.argv[1], '.cjs')}-${scheme}.png`) }).catch(() => {});
  } finally {
    await browser.close();
    await t.ctl('stop');
    daemon.kill();
    fs.rmSync(tmp, { recursive: true, force: true });
  }
  process.exit(failures ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
