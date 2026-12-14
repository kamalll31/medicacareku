// Smoke test k6: 1 VU, 1 iterasi, semua endpoint. Gagal (exit code != 0) bila ada pemeriksaan yang gagal.
import { check } from 'k6';
import { API, call, bodyOf, standardSetup, standardTeardown, runOp } from './lib/common.js';

export const options = {
  scenarios: { smoke: { executor: 'per-vu-iterations', vus: 1, iterations: 1, exec: 'smoke' } },
  thresholds: { checks: ['rate==1'] },
};
export const setup = standardSetup;
export const teardown = standardTeardown;

export function smoke(d) {
  check(call('GET', '/health', { op: 'catalog' }), { 'health 200': (r) => r.status === 200 });
  ['catalog', 'progress', 'book', 'replay', 'view', 'admin'].forEach((op) => runOp(op, d));
  const dash = call('GET', `/admin/dashboard?date=${d.serviceDate}`, { admin: d.token, op: 'admin' });
  check(dash, { 'dashboard 200': (r) => r.status === 200 && bodyOf(r).totalIssued >= 1 });
}
