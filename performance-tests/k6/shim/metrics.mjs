// Pengganti k6/metrics + registri sampel untuk dry-run.
export const registry = new Map();   // nama -> { type, samples: [{ value, tags }] }
function reg(name, type) { if (!registry.has(name)) registry.set(name, { type, samples: [] }); return registry.get(name); }
export function record(name, type, value, tags = {}) { reg(name, type).samples.push({ value: Number(value), tags }); }
class M { constructor(name) { this.name = name; reg(name, this.constructor.type); }
  add(value, tags = {}) { record(this.name, this.constructor.type, value === true ? 1 : value === false ? 0 : value, tags); } }
export class Counter extends M { static type = 'counter'; }
export class Rate extends M { static type = 'rate'; }
export class Trend extends M { static type = 'trend'; }
export class Gauge extends M { static type = 'gauge'; }

function pct(sorted, p) { if (!sorted.length) return 0; const i = (p / 100) * (sorted.length - 1); const lo = Math.floor(i), hi = Math.ceil(i);
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (i - lo); }
export function aggregate(type, samples, seconds) {
  const vals = samples.map((s) => s.value);
  if (type === 'trend') { const s = [...vals].sort((a, b) => a - b); const n = s.length;
    return { avg: n ? vals.reduce((a, b) => a + b, 0) / n : 0, min: s[0] ?? 0, med: pct(s, 50), max: s[n - 1] ?? 0,
      'p(90)': pct(s, 90), 'p(95)': pct(s, 95), 'p(99)': pct(s, 99), count: n }; }
  if (type === 'rate') { const passes = vals.filter((v) => v !== 0).length; return { rate: vals.length ? passes / vals.length : 0, passes, fails: vals.length - passes }; }
  if (type === 'counter') { const c = vals.reduce((a, b) => a + b, 0); return { count: c, rate: seconds ? c / seconds : 0 }; }
  return { value: vals[vals.length - 1] ?? 0 };
}
export function buildMetrics(thresholdKeys, seconds) {
  const out = {};
  for (const [name, { type, samples }] of registry) out[name] = { type, values: aggregate(type, samples, seconds) };
  for (const key of thresholdKeys) {   // sub-metrik "metrik{tag:nilai}"
    const m = key.match(/^([^{]+)\{([^:]+):(.+)\}$/);
    if (!m || !registry.has(m[1])) continue;
    const { type, samples } = registry.get(m[1]);
    out[key] = { type, values: aggregate(type, samples.filter((s) => String(s.tags[m[2]]) === m[3]), seconds) };
  }
  return out;
}
