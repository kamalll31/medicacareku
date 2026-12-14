import { record } from './metrics.mjs';
export function check(val, checks) {
  let all = true;
  for (const [name, fn] of Object.entries(checks)) {
    let ok = false;
    try { ok = !!fn(val); } catch (e) { ok = false; }
    record('checks', 'rate', ok ? 1 : 0, { check: name });
    if (!ok) all = false;
  }
  return all;
}
export const state = { slept: 0 };
export function sleep(s) { state.slept += s; }    // dry-run: tidak benar-benar tidur
export function group(name, fn) { return fn(); }
export function fail(msg) { throw new Error(msg); }
