// Pengganti k6/http: HTTP sinkron lewat worker + Atomics.wait.
import { Worker, MessageChannel, receiveMessageOnPort } from 'node:worker_threads';
import { record } from './metrics.mjs';

const sab = new SharedArrayBuffer(4);
const flag = new Int32Array(sab);
const { port1, port2 } = new MessageChannel();
const worker = new Worker(new URL('./http-worker.mjs', import.meta.url), { workerData: { sab, port: port2 }, transferList: [port2] });
worker.unref();

class Response {
  constructor(raw, req) { Object.assign(this, { status: raw.status, body: raw.body, headers: raw.headers, error: raw.error || '', request: req });
    this.timings = { duration: raw.duration, waiting: raw.duration, blocked: 0, connecting: 0, sending: 0, receiving: 0 }; }
  json() { return JSON.parse(this.body); }
}

const defaultExpected = (s) => s >= 200 && s < 400;
function expectedStatuses(...args) {
  return (s) => args.some((a) => (typeof a === 'number' ? a === s : s >= a.min && s <= a.max));
}

function request(method, url, body, params = {}) {
  const headers = params.headers || {};
  const req = { method, url, headers, body: body ?? null };
  Atomics.store(flag, 0, 0);
  port1.postMessage(req);
  Atomics.wait(flag, 0, 0);
  const raw = receiveMessageOnPort(port1).message;
  const res = new Response(raw, req);
  const tags = { ...(params.tags || {}) };
  const ok = (params.responseCallback || defaultExpected)(res.status);
  record('http_reqs', 'counter', 1, tags);
  record('http_req_duration', 'trend', raw.duration, tags);
  record('http_req_failed', 'rate', ok ? 0 : 1, tags);
  return res;
}
export default {
  request, expectedStatuses,
  get: (url, params) => request('GET', url, null, params),
  post: (url, body, params) => request('POST', url, body, params),
  put: (url, body, params) => request('PUT', url, body, params),
  patch: (url, body, params) => request('PATCH', url, body, params),
  del: (url, body, params) => request('DELETE', url, body, params),
};
