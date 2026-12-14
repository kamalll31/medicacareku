// E1/E2: profil perjalanan campuran (bagian 18.3). Contoh:
//   k6 run -e API_URL=https://xxx.execute-api.ap-southeast-2.amazonaws.com/dev -e VUS=25 \
//          -e ADMIN_TOKEN=... -e RUN_ID=E1-25vu-r1 performance-tests/k6/full-journey.js
// MODE=arrival -e RATE_STEPS=5,10,20,40 -e STEP_DURATION=60s : model terbuka untuk mencari titik jenuh (bagian 18.4).
import { buildOptions, standardSetup, standardTeardown, standardSummary, pickOp, runOp, think, MODE } from './lib/common.js';

export const options = buildOptions('journey');
export const setup = standardSetup;
export const teardown = standardTeardown;
export const handleSummary = standardSummary;

export function journey(d) {
  runOp(pickOp(), d);
  if (MODE !== 'arrival') think();   // model terbuka: laju ditentukan executor, tanpa think time
}
