// Menjalankan skrip k6 TANPA k6: node dryrun.mjs <skrip.js> [--vus 3] [--iters 15] [--env K=V ...]
// Mengganti modul k6/* dengan shim, menjalankan setup -> iterasi per VU -> teardown -> handleSummary.
// Memvalidasi logika skrip (alur, JSON path, metrik, ringkasan) -- bukan pengganti k6 untuk mengukur performa.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2);
const script = path.resolve(args.shift());
const opt = { vus: 3, iters: 15, env: {} };
while (args.length) {
  const a = args.shift();
  if (a === '--vus') opt.vus = parseInt(args.shift(), 10);
  else if (a === '--iters') opt.iters = parseInt(args.shift(), 10);
  else if (a === '--env') { const [k, ...v] = args.shift().split('='); opt.env[k] = v.join('='); }
}
globalThis.__ENV = { ...process.env, ...opt.env };
globalThis.__VU = 1; globalThis.__ITER = 0;

// salin pohon skrip ke direktori sementara dengan impor k6/* diarahkan ke shim
const srcDir = path.dirname(script);
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'k6dry-'));
const map = { 'k6/http': 'http.mjs', 'k6': 'k6.mjs', 'k6/metrics': 'metrics.mjs', 'k6/execution': 'execution.mjs' };
function copy(dir, out) {
  fs.mkdirSync(out, { recursive: true });
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (e.name === 'shim') continue;
    const s = path.join(dir, e.name), d = path.join(out, e.name.replace(/\.js$/, '.mjs'));
    if (e.isDirectory()) { copy(s, path.join(out, e.name)); continue; }
    if (!e.name.endsWith('.js')) continue;
    let code = fs.readFileSync(s, 'utf8');
    for (const [k, v] of Object.entries(map)) code = code.replaceAll(`from '${k}'`, `from '${pathToFileURL(path.join(here, v)).href}'`);
    code = code.replace(/from '(\.[^']+)\.js'/g, "from '$1.mjs'");
    fs.writeFileSync(d, code);
  }
}
copy(srcDir, tmp);
const mod = await import(pathToFileURL(path.join(tmp, path.basename(script).replace(/\.js$/, '.mjs'))).href);
const { default: exec } = await import(pathToFileURL(path.join(here, 'execution.mjs')).href);
const { buildMetrics, registry } = await import(pathToFileURL(path.join(here, 'metrics.mjs')).href);

const options = mod.options || {};
if (process.env.DRY_SHOW_OPTIONS) process.stderr.write('scenarios: ' + JSON.stringify(options.scenarios) + '\n');
const execName = Object.values(options.scenarios || {})[0]?.exec || 'default';
const fn = mod[execName] || mod.default;
const t0 = Date.now();
const data = mod.setup ? mod.setup() : undefined;
for (let vu = 1; vu <= opt.vus; vu++) {
  exec.vu.idInTest = vu;
  for (let i = 0; i < opt.iters; i++) { exec.vu.iterationInScenario = i; globalThis.__ITER = i; fn(data); }
}
if (mod.teardown) mod.teardown(data);
const seconds = Math.max((Date.now() - t0) / 1000, 0.001);
const metrics = buildMetrics(Object.keys(options.thresholds || {}), seconds);
let failedThreshold = false;
if (options.thresholds?.checks?.includes('rate==1') && metrics.checks?.values.rate !== 1) failedThreshold = true;
{ // laporan check (selalu dicetak ke stderr, seperti k6 mencetak checks)
  const c = registry.get('checks');
  const failing = {};
  for (const x of c?.samples || []) if (x.value === 0) failing[x.tags.check] = (failing[x.tags.check] || 0) + 1;
  process.stderr.write(`checks: ${(c?.samples || []).filter((x) => x.value !== 0).length} lulus, ${Object.values(failing).reduce((a, b) => a + b, 0)} gagal`
    + (Object.keys(failing).length ? ' -> ' + JSON.stringify(failing) : '') + '\n');
}
if (mod.handleSummary) {
  const out = mod.handleSummary({ metrics, state: { testRunDurationMs: seconds * 1000 }, options });
  for (const [k, v] of Object.entries(out)) {
    if (k === 'stdout') process.stdout.write(v);
    else if (k === 'stderr') process.stderr.write(v);
    else fs.writeFileSync(k, v);
  }
}
fs.rmSync(tmp, { recursive: true, force: true });
process.exit(failedThreshold ? 99 : 0);
