// Jalur baca: katalog, progres jadwal, dan detail tiket (tiap VU memesan satu tiket pada iterasi pertamanya).
import { buildOptions, standardSetup, standardTeardown, standardSummary, runOp, think, MODE } from './lib/common.js';

export const options = buildOptions('read');
export const setup = standardSetup;
export const teardown = standardTeardown;
export const handleSummary = standardSummary;

const OPS = ['catalog', 'catalog', 'progress', 'progress', 'view'];
export function read(d) {
  runOp(OPS[Math.floor(Math.random() * OPS.length)], d);
  if (MODE !== 'arrival') think();
}
