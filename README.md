# Medicacareku — backend serverless (tahap 2–5, v0.6.1)

Tahap 2–3: katalog dokter/jadwal, ambil tiket (nomor unik + kuota atomik + idempotency + satu tiket aktif
per telepon), token tiket HMAC, aksi admin, progres jadwal, dashboard.
Tahap 5: perangkat eksperimen (k6, seed, E3, E5, metrik CloudWatch, model biaya) — lihat `experiments/README.md`.
Tahap 4: WebSocket real-time — Lambda authorizer (token tiket atau JWT Cognito), connect/disconnect,
dan broadcaster dari DynamoDB Streams. **Belum ada**: frontend (tahap 6).

## Struktur
```
backend/src/    handlers/ services/ repositories/ authorization/ schemas/ utils/
backend/tests/  unit test (unittest; tanpa dependensi, kecuali test_jwt memakai PyJWT+cryptography bila ada)
infrastructure/ template.yaml (SAM, 37 resource)
performance-tests/k6/  full-journey.js queue-registration.js queue-read.js smoke.js lib/ shim/(dry-run tanpa k6)
experiments/    README.md(panduan E1-E5) run_k6.py e3_realtime.py e5_coldstart.py collect_metrics.py cost_model.py seed/ plan.py verify_integrity.py
scripts/        local_server.py  smoke_test.py  ws_smoke_test.py  wsclient.py  get_admin_token.py  check_template.py
```

## 1. Pemeriksaan lokal (tanpa AWS)
```
cd backend && PYTHONPATH=src python -m unittest discover -s tests -t .      # unit test
pip install pyyaml && python scripts/check_template.py                      # sintaks, referensi, siklus, route<->event
python scripts/local_server.py 8080                                         # emulator HTTP + WebSocket + "Streams"
python scripts/smoke_test.py    --api http://127.0.0.1:8080 --admin-token local-admin
python scripts/ws_smoke_test.py --api http://127.0.0.1:8080 --ws ws://127.0.0.1:8080 --admin-token local-admin
```

## 2. Deploy ke AWS (ap-southeast-2)
1. Kunci token tiket (SecureString, **tidak dibuat template**):
   ```
   python -c "import secrets;print(secrets.token_hex(32))"
   aws ssm put-parameter --region ap-southeast-2 --name /medicacareku/dev/ticket-hmac-key --type SecureString --value "<hasil di atas>"
   ```
2. Build dan deploy:
   ```
   cd infrastructure
   sam build
   sam deploy --guided --stack-name medicacareku-dev --region ap-southeast-2 --capabilities CAPABILITY_IAM
   ```
   Output: `ApiUrl`, `WebSocketUrl`, `UserPoolId`, `UserPoolClientId`.
3. Admin (email = username):
   ```
   aws cognito-idp admin-create-user --region ap-southeast-2 --user-pool-id <UserPoolId> --username admin@contoh.com --user-attributes Name=email,Value=admin@contoh.com Name=email_verified,Value=true --message-action SUPPRESS
   aws cognito-idp admin-set-user-password --region ap-southeast-2 --user-pool-id <UserPoolId> --username admin@contoh.com --password "<min. 10 karakter, huruf besar/kecil, angka>" --permanent
   aws cognito-idp admin-add-user-to-group --region ap-southeast-2 --user-pool-id <UserPoolId> --username admin@contoh.com --group-name admin
   ```
4. Token dan pengujian:
   ```
   python scripts/get_admin_token.py --client-id <UserPoolClientId> --username admin@contoh.com --password "<...>"
   python scripts/smoke_test.py    --api <ApiUrl> --admin-token <token>
   python scripts/ws_smoke_test.py --api <ApiUrl> --ws <WebSocketUrl> --admin-token <token>
   ```
5. Selesai: `sam delete --stack-name medicacareku-dev` lalu hapus parameter SSM
   (`aws ssm delete-parameter --name /medicacareku/dev/ticket-hmac-key --region ap-southeast-2`).

## Catatan penting
- **Kuota concurrency Lambda.** Throttle Lambda muncul sebagai **HTTP 503** pada HTTP API (bukan 429; 429 adalah
  throttle API Gateway). Kuota seluruh fungsi dipakai bersama, dan tahap 4 menambah tiga fungsi (authorizer,
  connection, broadcaster). Klien harus mengulang 503/429 dengan exponential backoff dan **Idempotency-Key yang
  sama** untuk `POST /queues` (aman); `smoke_test.py` sudah melakukannya dan melaporkan jumlah throttle.
  Pada kuota 10, broadcaster yang terkena throttle akan di-retry otomatis oleh Streams (maks. 2 kali).
- **Access log WebSocket default mati** (`EnableWsAccessLog=false`): WebSocket API butuh IAM role CloudWatch di
  pengaturan akun API Gateway. Aktifkan setelah role itu diset.
- **Deployment WebSocket.** Jika route WebSocket diubah pada update stack, buat deployment baru
  (`aws apigatewayv2 create-deployment --api-id <id> --stage-name dev`).
- Koneksi WebSocket maksimal 2 jam dan diputus bila idle 10 menit; klien harus reconnect lalu memanggil
  `GET /queues/{id}` untuk menyelaraskan status.
- Parameter eksperimen (RQ2): `sam deploy --parameter-overrides LambdaMemory=256 LambdaArchitecture=arm64`.

## Perbedaan dari dokumen v1.1 (untuk v1.2)
- Tanpa Pydantic dan Powertools; idempotency memakai item `IDEM#<key>` di QueueControl.
- GSI Queues: `schedule-status-index` (HASH `scheduleId#status`, RANGE `queueNumber`) dan `date-status-index`
  (HASH `queueDate`, RANGE `STATUS#nomor`).
- Tabel baru Connections (GSI `schedule-index`, TTL 3 jam). Admin boleh terhubung per jadwal (`scheduleId=`)
  atau untuk semua jadwal (tanpa parameter; disimpan sebagai `ALL`).
- Verifikasi JWT RS256 ditulis dengan pustaka standar (PyJWT/cryptography tidak ada di runtime Lambda dan
  wheel-nya bergantung arsitektur, yang justru variabel eksperimen). Hanya RS256, `token_use=access`, issuer
  dan `client_id` dicocokkan, JWKS di-cache 1 jam dan dimuat ulang sekali bila `kid` tidak dikenal.
- `$connect`, `$disconnect`, dan `$default` ditangani satu fungsi (`ws_connection`).
- Pesan WebSocket memuat `emittedAt` (waktu kirim broadcaster) dan `changedAt` (waktu perubahan menurut stream)
  untuk mengukur lag; tidak memuat nama atau telepon.
- Throttle Lambda pada HTTP API = 503 (koreksi bagian 13.5 dan 18.4).

## Riwayat perubahan
- **v0.6.1** — `compare.py`: integritas **parsial** dari `k6.log` (`tickets_booked` k6 vs `LAST_ISSUED` server) bila verifikasi penuh gagal;
  `run_k6.py --collect`: ambil ulang otomatis metrik yang tampak tidak lengkap dan meneruskan `--aws`; daftar periksa sesi E1 + E3.
- **v0.6** — perbaikan dari analisis data E2 asli: (1) `run_k6.py` memakai tanggal jadwal unik per run agar data tidak menumpuk
  (menumpuknya data membuat RRU/biaya total mengikuti urutan waktu); (2) backend: `GET /admin/queues?scheduleId=` (verifikasi
  tidak lagi membaca semua tiket hari itu; butuh `sam build && sam deploy`); (3) `compare.py`: koersi tipe `memory`/`vus` (cek blok
  lengkap sebelumnya diam-diam tidak berfungsi pada data nyata karena string vs angka), deteksi metrik CloudWatch tidak lengkap,
  peringatan korelasi RRU–waktu, pembulatan angka signifikan (sebelumnya biaya ~0,0002 tampil 0,0), kolom `lam_ex_admin`;
  (4) `collect_metrics.py --refresh` memperbaiki metrik tanpa stack; (5) `cost_model.py run-all` menandai baris mencurigakan.
- **v0.5** — alat analisis pasca-E2: `compare.py` (rentang min..maks antar-ulangan, pembanding x86_64 vs arm64 berbasis rentang,
  deteksi jendela metrik tumpang tindih, `--functions`, CSV per konfigurasi dan per run), `cost_model.py run-all` (porsi komponen
  biaya), `summarize_e5.py` (cold start sisi server, gagal total ditandai). `collect_metrics.py` mencatat `Timeout` fungsi.
- **v0.4.3** — `compare.py`: pemeriksa konsistensi lintas-run (variabel terkontrol identik, durasi sebanding, integritas, label
  konfigurasi, blok lengkap vs rencana, E5 ada) dan ringkasan median per konfigurasi (+ CSV). Jalankan sebelum pindah blok E2.
- **v0.4.2** — `collect_metrics.py` menampilkan contoh pesan error (timeout / OOM / exception) per fungsi bila `Errors` > 0;
  `fetch_prices.py` mengisi `prices.json` dari AWS Price List API (dengan jejak asal); panduan: 128 MB tetap masuk E2, E3 dikunci
  pada 512 MB/x86_64, dan cold start efektif = Init + kelebihan durasi invokasi pertama (inisialisasi lambat di `deps.py`).
- **v0.4.1** — E1 berjalan di AWS (k6, `run_k6.py`, `collect_metrics.py` terbukti). Pengaman baru di `run_k6.py`: verifikasi
  memory/arsitektur ter-deploy terhadap label (`lambda_config.py`) dan pemeriksaan sisa umur token; `plan.py` default E2 = 10 VU;
  `collect_metrics.py` mencetak tabel durasi/cold start per fungsi; panduan E2 diperjelas (pilot 128 MB, `--parameter-overrides`).
- **v0.4** — Tahap 5: skrip k6 (full-journey, queue-registration, queue-read, smoke) dengan harness dry-run Node; seed;
  pembungkus `run_k6.py`; E3 (`e3_realtime.py`), E5 (`e5_coldstart.py`), `collect_metrics.py`, `cost_model.py`, `plan.py`,
  `verify_integrity.py`. k6, AWS CLI, dan SAM **belum pernah dijalankan** di lingkungan pembuatan (lihat bagian terakhir).
- **v0.3** — hasil WebSocket smoke test di AWS (22/23): FAIL dan "latency 16 detik" ternyata artefak skrip tes
  (pesan dibuang saat menunggu pesan lain; waktu dicap saat dibaca, bukan saat tiba). `ws_smoke_test.py` ditulis
  ulang dengan pembaca per-klien. Server: pesan ke satu koneksi dikirim **berurutan** (antar-koneksi tetap paralel)
  agar `IN_SERVICE` tidak bisa tiba sebelum `CALLED`; pesan `queue.updated` membawa `seq` monoton (klien membuang
  pesan dengan `seq` lebih kecil dari yang sudah ditampilkan); `emittedAt` dicap saat kirim; statistik broadcaster
  mencatat `errorCodes` dan `lagMs` (stream -> broadcaster); `MaximumBatchingWindowInSeconds: 0` dibuat eksplisit.
- v0.2 — tahap 4 (WebSocket). v0.1 — tahap 2–3 (HTTP API).

## Yang belum terverifikasi di AWS
`repositories/dynamo.py` (tahap 2–3) terbukti benar oleh smoke test 26/27 di AWS. **Belum diuji di AWS**: seluruh
tahap 4 — resource WebSocket di template, `repositories` untuk koneksi, `ws_sender.py` (boto3
`apigatewaymanagementapi`), event source mapping Streams, dan verifikasi JWT terhadap JWKS Cognito asli.
Logika diuji lewat unit test dan emulator lokal; `ws_smoke_test.py` pada deploy pertama adalah verifikasinya.
(Pembaruan: tahap 4 lulus 22/23 di AWS; satu kegagalan itu artefak skrip tes, diperbaiki di v0.3. Perubahan urutan
pengiriman dan statistik `errorCodes`/`lagMs` di v0.3 baru terverifikasi lewat unit test dan emulator.)

### Tahap 5: yang terverifikasi dan yang belum
- **Terverifikasi (lokal):** skrip k6 dijalankan lewat harness dry-run (modul `k6/*` diganti shim, HTTP nyata ke emulator);
  `run_k6.py` (dengan stub k6), `e3_realtime.py` (ws dan polling), `verify_integrity.py`, `plan.py`, `seed.py`; rumus
  `cost_model.py` dan parser/pemilih dimensi lewat unit test dengan angka hitungan manual.
- **Belum terverifikasi:** k6 sungguhan (harness tidak meniru semantik executor/VU/threshold k6), seluruh pemanggilan AWS CLI di
  `e5_coldstart.py` dan `collect_metrics.py` (diuji dengan AWS CLI palsu: hanya alur dan parser), serta bentuk keluaran
  CloudWatch/Logs Insights di akunmu. Jalankan satu run kecil (`--vus 2 --steady 30s`) dan `collect_metrics.py` lebih dulu.
