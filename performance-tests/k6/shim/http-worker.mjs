import { workerData } from 'node:worker_threads';
const { sab, port } = workerData;
const flag = new Int32Array(sab);
port.on('message', async (req) => {
  const t0 = performance.now();
  let out;
  try {
    const r = await fetch(req.url, { method: req.method, headers: req.headers, body: req.body ?? undefined });
    const text = await r.text();
    out = { status: r.status, body: text, headers: Object.fromEntries(r.headers), duration: performance.now() - t0 };
  } catch (e) {
    out = { status: 0, body: '', headers: {}, error: String(e), duration: performance.now() - t0 };
  }
  port.postMessage(out);
  Atomics.store(flag, 0, 1);
  Atomics.notify(flag, 0);
});
