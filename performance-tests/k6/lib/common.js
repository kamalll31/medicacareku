// Pustaka bersama skrip k6 Medicacareku. Ditulis untuk k6 v1.x (ES module).
import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter, Rate } from 'k6/metrics';
import exec from 'k6/execution';

// ---------------------------------------------------------------- konfigurasi (env)
export const API = (__ENV.API_URL || '').replace(/\/$/, '');
export const MODE = __ENV.MODE || 'vus';                 // vus (model tertutup) | arrival (model terbuka)
export const VUS = parseInt(__ENV.VUS || '10', 10);
export const RAMP = __ENV.RAMP || '30s';
export const STEADY = __ENV.STEADY || '5m';
export const THINK_MIN = parseFloat(__ENV.THINK_MIN || '1');
export const THINK_MAX = parseFloat(__ENV.THINK_MAX || '3');
export const RUN_ID = (__ENV.RUN_ID || 'run').replace(/[^A-Za-z0-9_-]/g, '-');
const MIX = parseMix(__ENV.MIX || 'catalog:50,progress:20,book:20,view:5,admin:5');
export const OPS = ['catalog', 'progress', 'book', 'view', 'admin', 'replay'];

// ---------------------------------------------------------------- metrik kustom
export const throttled = new Counter('throttled_responses');   // 429 / 503
export const conflicts = new Counter('business_conflicts');    // 409 (kuota penuh, transisi tidak valid, dst.)
export const booked = new Counter('tickets_booked');
export const opSuccess = new Rate('op_success');               // keberhasilan fungsional per operasi

function parseMix(spec) {
  const items = spec.split(',').map((p) => { const [op, w] = p.split(':'); return { op: op.trim(), w: parseFloat(w) }; });
  const total = items.reduce((a, b) => a + b.w, 0);
  let acc = 0;
  return items.map((i) => { acc += i.w / total; return { op: i.op, cum: acc }; });
}

export function pickOp(r) {
  const x = r === undefined ? Math.random() : r;
  for (const m of MIX) if (x <= m.cum) return m.op;
  return MIX[MIX.length - 1].op;
}

// ---------------------------------------------------------------- HTTP
export function call(method, path, o = {}) {
  const headers = { 'Content-Type': 'application/json', ...(o.headers || {}) };
  if (o.admin) headers.Authorization = 'Bearer ' + o.admin;
  if (o.ticketToken) headers['X-Ticket-Token'] = o.ticketToken;
  const params = {
    headers,
    timeout: __ENV.HTTP_TIMEOUT || '30s',
    tags: { op: o.op || 'other', name: o.name || `${method} ${path}` },
    responseCallback: http.expectedStatuses(...(o.expected || [{ min: 200, max: 299 }])),
  };
  const res = http.request(method, API + path, o.body ? JSON.stringify(o.body) : null, params);
  if (res.status === 429 || res.status === 503) throttled.add(1, { op: o.op || 'other' });
  if (res.status === 409) conflicts.add(1, { op: o.op || 'other' });
  return res;
}

export function bodyOf(res) {
  try { return res.json(); } catch (e) { return {}; }
}

// ---------------------------------------------------------------- data uji
const pad = (n, w) => String(n).padStart(w, '0');
let bookCounter = 0;

export function nextPhone() {          // unik per (VU, urutan); jadwal baru per run mencegah tabrakan antar-run
  bookCounter += 1;
  return '08' + pad(exec.vu.idInTest % 1000, 3) + pad(bookCounter, 7);
}

export function idemKey(tag) {
  return `k6-${RUN_ID}-${exec.vu.idInTest}-${tag}-${bookCounter}`.slice(0, 128);
}

export function wibTomorrow() {
  return new Date(Date.now() + 7 * 3600 * 1000 + 86400 * 1000).toISOString().slice(0, 10);
}

// ---------------------------------------------------------------- setup: token admin + jadwal khusus run
function cognitoToken() {
  const res = http.post(`https://cognito-idp.${__ENV.AWS_REGION || 'ap-southeast-2'}.amazonaws.com/`, JSON.stringify({
    AuthFlow: 'USER_PASSWORD_AUTH', ClientId: __ENV.CLIENT_ID,
    AuthParameters: { USERNAME: __ENV.ADMIN_USER, PASSWORD: __ENV.ADMIN_PASSWORD },
  }), { headers: { 'Content-Type': 'application/x-amz-json-1.1', 'X-Amz-Target': 'AWSCognitoIdentityProviderService.InitiateAuth' } });
  if (res.status !== 200) throw new Error('Login Cognito gagal: ' + res.status);
  return res.json().AuthenticationResult.AccessToken;
}

export function standardSetup() {
  const token = __ENV.ADMIN_TOKEN || cognitoToken();
  if (__ENV.SCHEDULE_ID) {   // disiapkan pembungkus run_k6.py
    return { token, scheduleId: __ENV.SCHEDULE_ID, serviceDate: __ENV.SERVICE_DATE || wibTomorrow(), doctorId: __ENV.DOCTOR_ID || '' };
  }
  const adm = { admin: token, op: 'setup' };
  const docs = bodyOf(call('GET', '/doctors', { op: 'setup' })).items || [];
  let doctorId = docs.length ? docs[0].doctorId : null;
  if (!doctorId) {
    const d = call('POST', '/admin/doctors', { ...adm, body: { name: 'dr. Beban Uji', serviceCategory: 'UMUM' }, expected: [201] });
    doctorId = bodyOf(d).doctorId;
  }
  const date = wibTomorrow();
  const s = call('POST', '/admin/schedules', {
    ...adm, expected: [201],
    body: { doctorId, serviceDate: date, startTime: '06:00', endTime: '23:59', quota: parseInt(__ENV.QUOTA || '100000', 10) },
  });
  if (s.status !== 201) throw new Error('Gagal membuat jadwal uji: ' + s.status + ' ' + s.body);
  return { token, scheduleId: bodyOf(s).scheduleId, serviceDate: date, doctorId };
}

export function standardTeardown(data) {
  const p = bodyOf(call('GET', `/schedules/${data.scheduleId}/progress`, { op: 'teardown' }));
  // dibaca oleh run_k6.py / verify_integrity.py
  console.log(`RUN_SCHEDULE_ID=${data.scheduleId} LAST_ISSUED=${p.lastIssuedNumber}`);
}

// ---------------------------------------------------------------- operasi (state tiket disimpan per VU)
const mine = [];   // tiket yang dipesan VU ini: { id, token, number, status }

export function opCatalog(d) {
  const a = call('GET', '/doctors', { op: 'catalog', name: 'GET /doctors' });
  const b = call('GET', `/schedules?date=${d.serviceDate}`, { op: 'catalog', name: 'GET /schedules' });
  return opSuccess.add(check(a, { 'doctors 200': (r) => r.status === 200 }) & check(b, { 'schedules 200': (r) => r.status === 200 }), { op: 'catalog' });
}

export function opProgress(d) {
  const r = call('GET', `/schedules/${d.scheduleId}/progress`, { op: 'progress', name: 'GET /schedules/{id}/progress' });
  return opSuccess.add(check(r, { 'progress 200': (x) => x.status === 200 && 'currentNumber' in bodyOf(x) }), { op: 'progress' });
}

export function opBook(d, tag = 'b') {
  const body = { scheduleId: d.scheduleId, patientName: 'Pasien Uji', patientPhone: nextPhone() };
  const key = idemKey(tag);
  const r = call('POST', '/queues', { op: 'book', name: 'POST /queues', body, headers: { 'Idempotency-Key': key } });
  const ok = check(r, { 'book 201': (x) => x.status === 201 });
  opSuccess.add(ok, { op: 'book' });
  if (ok) {
    const t = bodyOf(r);
    mine.push({ id: t.queueId, token: t.ticketToken, number: t.queueNumber, status: 'BOOKED', body, key });
    booked.add(1);
  }
  return ok;
}

export function opReplay(d) {   // kirim ulang permintaan yang sama: harus 200 + tiket sama (idempotency)
  const t = mine[mine.length - 1];
  if (!t) return opBook(d, 'r');
  const r = call('POST', '/queues', { op: 'replay', name: 'POST /queues (replay)', body: t.body, headers: { 'Idempotency-Key': t.key } });
  return opSuccess.add(check(r, { 'replay 200 tiket sama': (x) => x.status === 200 && bodyOf(x).queueId === t.id }), { op: 'replay' });
}

export function opView(d) {
  if (!mine.length && !opBook(d, 'v')) return false;
  const t = mine[Math.floor(Math.random() * mine.length)];
  const r = call('GET', `/queues/${t.id}`, { op: 'view', name: 'GET /queues/{id}', ticketToken: t.token });
  return opSuccess.add(check(r, { 'view 200': (x) => x.status === 200 && 'patientsAhead' in bodyOf(x) }), { op: 'view' });
}

export function opAdmin(d) {
  const pend = mine.find((t) => t.status === 'BOOKED');
  if (pend && Math.random() < 0.6) {
    const r = call('POST', `/admin/queues/${pend.id}/check-in`, { op: 'admin', name: 'POST /admin/queues/{id}/check-in', admin: d.token });
    if (r.status === 200) pend.status = 'CHECKED_IN';
    return opSuccess.add(check(r, { 'check-in 200': (x) => x.status === 200 }), { op: 'admin' });
  }
  const r = call('POST', `/admin/schedules/${d.scheduleId}/call-next`, {
    op: 'admin', name: 'POST /admin/schedules/{id}/call-next', admin: d.token, expected: [200, 404] });
  return opSuccess.add(check(r, { 'call-next 200/404': (x) => x.status === 200 || x.status === 404 }), { op: 'admin' });
}

const HANDLERS = { catalog: opCatalog, progress: opProgress, book: opBook, view: opView, admin: opAdmin, replay: opReplay };

export function runOp(op, d) { return HANDLERS[op](d); }
export function think() { sleep(THINK_MIN + Math.random() * (THINK_MAX - THINK_MIN)); }

// ---------------------------------------------------------------- opsi k6
export function scenarioOptions(execName) {
  if (MODE === 'arrival') {
    const steps = (__ENV.RATE_STEPS || '5,10,20,40').split(',').map((s) => parseInt(s, 10));
    const hold = __ENV.STEP_DURATION || '60s';
    const stages = [];
    steps.forEach((r) => { stages.push({ duration: '5s', target: r }); stages.push({ duration: hold, target: r }); });
    return { main: { executor: 'ramping-arrival-rate', exec: execName, startRate: 1, timeUnit: '1s', stages,
      preAllocatedVUs: parseInt(__ENV.PRE_VUS || '50', 10), maxVUs: parseInt(__ENV.MAX_VUS || '300', 10) } };
  }
  return { main: { executor: 'ramping-vus', exec: execName, startVUs: 0, gracefulRampDown: '10s', gracefulStop: '30s',
    stages: [{ duration: RAMP, target: VUS }, { duration: STEADY, target: VUS }, { duration: RAMP, target: 0 }] } };
}

export function buildOptions(execName, extraThresholds = {}) {
  const thresholds = { ...extraThresholds };
  // ambang longgar hanya agar sub-metrik per operasi muncul di ringkasan
  OPS.forEach((op) => {
    thresholds[`http_req_duration{op:${op}}`] = ['max>=0'];
    thresholds[`http_req_failed{op:${op}}`] = ['rate>=0'];
  });
  return {
    scenarios: scenarioOptions(execName),
    thresholds,
    summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max', 'count'],
    tags: { run_id: RUN_ID, exp: __ENV.EXPERIMENT || 'adhoc' },
    discardResponseBodies: false,
  };
}

// ---------------------------------------------------------------- ringkasan
function v(m, k) { return m && m.values && m.values[k] !== undefined ? m.values[k] : null; }
const f = (x) => (x === null ? '-' : (Math.round(x * 10) / 10).toString());

export function makeSummary(data) {
  const lines = [`\n=== ${RUN_ID} (${__ENV.EXPERIMENT || 'adhoc'}, mode ${MODE}) ===`];
  lines.push('op          n      p50     p95     p99     max    gagal%');
  OPS.forEach((op) => {
    const d = data.metrics[`http_req_duration{op:${op}}`];
    const fl = data.metrics[`http_req_failed{op:${op}}`];
    if (!d || !v(d, 'count')) return;
    lines.push(`${op.padEnd(10)}${String(v(d, 'count')).padStart(6)}${f(v(d, 'med')).padStart(8)}${f(v(d, 'p(95)')).padStart(8)}`
      + `${f(v(d, 'p(99)')).padStart(8)}${f(v(d, 'max')).padStart(8)}${f(v(fl, 'rate') === null ? null : v(fl, 'rate') * 100).padStart(9)}`);
  });
  const thr = data.metrics.throttled_responses, dropped = data.metrics.dropped_iterations, reqs = data.metrics.http_reqs;
  lines.push(`\nrequest total=${v(reqs, 'count')}  rate=${f(v(reqs, 'rate'))}/s  throttled(429/503)=${v(thr, 'count') || 0}`
    + `  409=${v(data.metrics.business_conflicts, 'count') || 0}  dropped_iterations=${v(dropped, 'count') || 0}`);
  lines.push(`op_success=${f(v(data.metrics.op_success, 'rate') === null ? null : v(data.metrics.op_success, 'rate') * 100)}%\n`);
  return lines.join('\n');
}

export function standardSummary(data) {
  const meta = {
    run_id: RUN_ID, experiment: __ENV.EXPERIMENT || 'adhoc', mode: MODE, vus: VUS, rate_steps: __ENV.RATE_STEPS || null,
    memory: __ENV.LAMBDA_MEMORY || null, arch: __ENV.LAMBDA_ARCH || null, lambda_quota: __ENV.LAMBDA_QUOTA || null,
    mix: __ENV.MIX || 'default', think: [THINK_MIN, THINK_MAX], api: API, schedule_id: __ENV.SCHEDULE_ID || null,
  };
  const path = __ENV.SUMMARY_PATH || 'k6-summary.json';
  return { stdout: makeSummary(data), [path]: JSON.stringify({ meta, metrics: data.metrics, state: data.state || null }, null, 2) };
}
