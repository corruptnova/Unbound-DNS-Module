// The WebUI's tests, end to end: every part-*.cjs in both colour schemes,
// each with a fake phone and a browser of its own (harness.cjs), side by side.
//
//   node tests/webui/webui.test.cjs [--screenshots DIR] [PART...]
//
// One part alone: node tests/webui/part-home.cjs light|dark
'use strict';

const { spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const args = process.argv.slice(2);
const at = args.indexOf('--screenshots');
const shots = at < 0 ? [] : ['--screenshots', path.resolve(args.splice(at, 2)[1])];
const parts = fs.readdirSync(__dirname).filter((f) => /^part-.*\.cjs$/.test(f))
  .map((f) => f.slice(5, -4)).filter((p) => !args.length || args.includes(p));
// The slowest first, so that none is left to run alone at the end.
const slow = ['home', 'settings'];
parts.sort((a, b) => slow.includes(b) - slow.includes(a));
const jobs = parts.flatMap((p) => ['light', 'dark'].map((s) => [p, s]));
let failed = jobs.length ? 0 : 1;

async function worker() {
  for (let job; (job = jobs.shift());) {
    const [part, scheme] = job;
    const start = Date.now();
    const out = [];
    const code = await new Promise((resolve) => {
      const p = spawn(process.execPath, [path.join(__dirname, `part-${part}.cjs`), scheme, ...shots]);
      for (const s of [p.stdout, p.stderr]) s.on('data', (d) => out.push(d));
      p.on('close', resolve);
    });
    if (code !== 0) failed++;
    console.log(`--- ${part} (${scheme}): ${code === 0 ? 'passed' : 'FAILED'}, ${Math.round((Date.now() - start) / 1000)} s\n${Buffer.concat(out)}`);
  }
}

// Mostly waiting for the module, so more than one per processor.
Promise.all(Array.from({ length: Math.max(4, 2 * os.cpus().length) }, worker)).then(() => {
  console.log(failed ? `webui: ${failed} parts failed` : 'webui: all passed');
  process.exit(failed ? 1 : 0);
});
