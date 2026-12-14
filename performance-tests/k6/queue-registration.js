// Jalur tulis: pendaftaran tiket (nomor unik, kuota, kunci telepon, idempotency). 10% iterasi mengirim ulang
// permintaan yang sama untuk menguji replay idempotent (harus 200 dan tiket sama).
import { buildOptions, standardSetup, standardTeardown, standardSummary, runOp, think, MODE } from './lib/common.js';

export const options = buildOptions('register', {
  'op_success{op:book}': ['rate>=0'], 'op_success{op:replay}': ['rate>=0'],
});
export const setup = standardSetup;
export const teardown = standardTeardown;
export const handleSummary = standardSummary;

export function register(d) {
  runOp(Math.random() < 0.1 ? 'replay' : 'book', d);
  if (MODE !== 'arrival') think();
}
