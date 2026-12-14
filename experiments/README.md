# Panduan eksperimen E1–E5 (Tahap 5)

Semua perintah dijalankan dari **root proyek** (`medicacareku/`). Ganti `<ApiUrl>`, `<WebSocketUrl>`, `<Token>` dengan
output deploy. Hasil tiap run tersimpan di `experiments/results/<run-id>/`.

| Eksperimen | Menjawab | Alat | Jumlah run | Perkiraan waktu* |
|---|---|---|---|---|
| E1 beban 10/25/50/100 VU | RQ1 | `run_k6.py` + k6 `full-journey.js` | 4 level × 3 ulangan | ~9 menit per run |
| E2 memory × arsitektur | RQ2 | `sam deploy` + `run_k6.py` + E5 | 8 konfigurasi × 3 ulangan | ~40 menit per konfigurasi |
| E3 WebSocket vs polling | RQ3 | `e3_realtime.py` | 3 mekanisme × 2 ukuran × 3 ulangan | ~12 menit per run |
| E4 proyeksi biaya | RQ4 | `collect_metrics.py` + `cost_model.py` | tanpa run baru | menit |
| E5 cold start | RQ1/RQ2 | `e5_coldstart.py` | ≥30 sampel/fungsi/konfigurasi | ~12 menit per konfigurasi |

\*Kasar, termasuk menunggu metrik CloudWatch (~2,5 menit). Pecah menjadi beberapa sesi; **hapus stack di akhir tiap sesi**.

## 0. Prasyarat (sekali)
- **k6** (`k6 version`): `winget install k6` / `choco install k6` / `brew install k6`. AWS CLI v2 terkonfigurasi untuk
  akunmu (`aws sts get-caller-identity`). Python 3.9+. Tanpa paket tambahan.
- Isi `experiments/prices.json` dengan `python experiments/fetch_prices.py` (periksa keluarannya) lalu `--write`: tarif diambil dari
  AWS Price List API untuk **ap-southeast-2** beserta jejak asal dan tanggalnya. Cocokkan 2–3 angka dengan AWS Pricing Calculator;
  tarif yang dilaporkan `BELUM TERPECAHKAN` dan `always_on_reference.monthly_usd` diisi manual.
- Jalankan k6 dari **mesin dan jaringan yang sama** untuk semua run, dan catat di run-log (lokasi, koneksi).
- Agar token admin selalu segar (berlaku 60 menit), set sekali per terminal: `CLIENT_ID`, `ADMIN_USER`, `ADMIN_PASSWORD`
  (lalu `--admin-token` tidak perlu diberikan).

## 1. Awal setiap sesi
1. Deploy / pastikan stack hidup (lihat `README.md` utama). Catat memory, arsitektur, dan **kuota concurrency terapan**
   (Service Quotas → Lambda → Concurrent executions).
2. `python scripts/smoke_test.py --api <ApiUrl> --admin-token <Token>` harus lulus (28/28) dan
   `python scripts/ws_smoke_test.py ...` (25/25).
3. `python experiments/seed/seed.py --api <ApiUrl> --admin-token <Token>` (dataset katalog konsisten).
4. Baseline jaringan: jalankan `k6 run -e API_URL=<ApiUrl> ...`/`curl` ke `GET /health` (tanpa database) beberapa kali dan
   catat median round-trip. Nilai ini dipakai memisahkan latency jaringan dari latency fungsi (bagian 18.9).
5. Buat urutan run acak: `python experiments/plan.py E1 --reps 3 --seed 42` lalu centang satu per satu.

## 2. Kuota concurrency: apa yang bisa dan tidak bisa dijalankan
Kuota berlaku untuk seluruh fungsi di akun. Throttle Lambda tampil sebagai **HTTP 503** (API Gateway sendiri: 429).
Perkiraan kasar (hukum Little): `concurrency ≈ request/detik × durasi rata-rata fungsi (detik)`. Pada model tertutup dengan
think time 1–3 detik, `request/detik ≈ VU / (think + latency)`. **Ukur, jangan percaya perkiraan:**

1. Jalankan E1 pada 10 VU lebih dulu, lalu `collect_metrics.py`. Lihat `totals.lambda_peak_concurrency_account` dan
   `totals.lambda_throttles`.
2. Ekstrapolasi kasar ke level lain: puncak ≈ puncak10VU × (VU/10). Tambah margin untuk cold start saat ramp-up (naikkan
   `--ramp 60s`).

| Kondisi | Rencana |
|---|---|
| Perkiraan puncak < kuota, throttle = 0 | Jalankan E1/E2 seperti biasa. (Contoh nyata: 10 VU, 512 MB → puncak 4 dari kuota 10; 25 VU diperkirakan ≈ 10, jadi **pilot** dulu.) |
| Kuota 10 dan 50/100 VU melampaui | Jalankan level yang aman, lalu **mode arrival** untuk mencari titik jenuh: `--mode arrival --rate-steps 5,10,20,40,80 --step-duration 60s`. Laporkan laju tempat `throttled_responses` dan `dropped_iterations` mulai muncul sebagai **temuan kapasitas akun**. |
| Kuota naik (1.000) | Jalankan seluruh E1–E2. Tetap laporkan `Throttles`. |

Jangan menggabungkan hasil dari kuota berbeda dalam satu perbandingan. E2 dijalankan pada beban yang tidak melampaui kuota.

## 3. E1 — beban bertahap (RQ1)
Konfigurasi tetap: 512 MB, x86_64 (baseline; tinjau setelah smoke test).
```
python experiments/run_k6.py --exp E1 --script full-journey --vus 10 --rep 1 --api <ApiUrl> \
   --memory 512 --arch x86_64 --lambda-quota 10 --stack <nama-stack> --region ap-southeast-2 --collect
```
Ulangi untuk 25, 50, 100 VU × 3 ulangan menurut `plan-E1.json`. Satu run: ramp 30 s, steady 5 m, ramp-down 30 s, think 1–3 s,
bauran 50% katalog / 20% progres / 20% pesan tiket / 5% lihat tiket / 5% aksi admin (`--mix` untuk mengubah).
Skrip lain: `queue-registration` (jalur tulis + replay idempotent) dan `queue-read` (jalur baca).
Mode terbuka untuk titik jenuh: tambahkan `--mode arrival --rate-steps 5,10,20,40 --step-duration 60s`.

Yang diperiksa setiap run (`run_k6.py` mencetaknya):
- `integrity.json`: `duplicate_numbers` **harus 0**, `over_quota` **false**; `gaps` dilaporkan (nomor terbit tanpa tiket).
- `k6-summary.json`: p50/p95/p99 per operasi, `throttled_responses`, `business_conflicts` (harus 0 karena kuota besar),
  `dropped_iterations` (>0 pada mode arrival = VU habis = jenuh).
- Run yang `k6_exit_code` bukan 0/99, atau terganggu (jaringan putus), **diulang** dan alasannya dicatat.

## 4. E2 — memory × arsitektur (RQ2)
**Aturan emas:** beban (VU, durasi, bauran), kuota, region, dan mesin k6 harus **identik untuk semua 8 konfigurasi**; hanya
memory dan arsitektur yang berubah. Urutan **konfigurasi** diacak, ulangannya berturut-turut:
`python experiments/plan.py E2 --reps 3 --e2-vus 10` (default 10 VU).

**Pilot dulu pada konfigurasi paling lambat (128 MB).** Concurrency ∝ laju × durasi, dan 128 MB mendapat CPU jauh lebih kecil,
jadi durasi fungsi bisa beberapa kali lipat dan puncak concurrency naik (perkiraan: dari ~4 pada 512 MB bisa mendekati/melewati
kuota 10 — **ukur, jangan percaya perkiraan ini**). Jalankan satu run 128 MB (tidak dihitung sebagai data). Bila
`lambda_peak_concurrency_account` > ~7 atau `lambda_throttles` > 0, turunkan VU untuk **seluruh** E2 (mis. `--e2-vus 5`) atau
tunggu kenaikan kuota. Run yang ter-throttle pada satu konfigurasi saja membuat perbandingan tidak sah.

Per konfigurasi (dari folder `infrastructure/`):
```
sam deploy --no-confirm-changeset --no-fail-on-empty-changeset --parameter-overrides LambdaMemory=<M> LambdaArchitecture=<A> <parameter-lain-yang-bukan-default>
python scripts/smoke_test.py --api <ApiUrl> --admin-token <Token>          # pemanasan sekaligus cek fungsi
python experiments/run_k6.py --exp E2 --script full-journey --vus 10 --rep 1 --api <ApiUrl> \
   --memory <M> --arch <A> --lambda-quota <K> --stack <nama-stack> --collect      # ulangi rep 2 dan 3
python experiments/e5_coldstart.py --stack <nama-stack> --api <ApiUrl> --label m<M>-<A> --samples 30
```
- `--parameter-overrides` di baris perintah **menggantikan seluruh** `parameter_overrides` di `samconfig.toml`. Bila kamu pernah
  mengisi parameter non-default saat `--guided` (mis. `AllowedOrigin`, `ApiThrottleRate`), sebutkan lagi di sini, atau edit
  `samconfig.toml` lalu jalankan `sam deploy` tanpa `--parameter-overrides`.
- **Jangan beri `--admin-token` tetap pada sesi panjang**: token berlaku 60 menit. Set `CLIENT_ID`, `ADMIN_USER`, `ADMIN_PASSWORD`
  agar tiap run mengambil token segar. `run_k6.py` menolak mulai bila sisa umur token tidak cukup.
- `run_k6.py` kini **memverifikasi** memory dan arsitektur yang sungguh ter-deploy terhadap `--memory/--arch` dan menolak jalan
  bila beda (atau update fungsi belum selesai). Hasilnya disimpan di `run.json → lambda_config`.
- Mengubah arsitektur lewat CloudFormation seharusnya pembaruan di tempat, tetapi fungsi di template memakai `FunctionName`
  tetap. Bila `sam deploy` gagal dengan pesan penggantian/“already exists”, hapus stack lalu deploy ulang dengan arsitektur baru.
- Tidak perlu `sam build` ulang bila kode tidak berubah (tanpa dependensi native).

**Satu blok baru selesai bila:** 3 ulangan (`--rep 1..3`) **dan** E5 (30 sampel) sudah ada **dan**
`python experiments/compare.py E2 --plan experiments/results/plan-E2.json` tidak mencetak `[GAGAL]`. Urutan di dalam blok:
deploy → `smoke_test.py` (pemanasan, sama untuk semua blok) → rep 1 → rep 2 → rep 3 → E5. Jangan memindah blok sebelum itu.
`compare.py` memeriksa bahwa VU, ramp, steady, bauran, kuota, dan durasi **identik di semua run** (run yang diperpendek di satu
blok membuat seluruh perbandingan tidak sah), bahwa label memory/arsitektur cocok dengan konfigurasi sebenarnya, serta
mencetak ringkasan median antar-ulangan per konfigurasi dan menulis `results/summary-E2.csv`.
Coba E5 dulu dengan `--samples 3` untuk memastikan parsing log berjalan di akunmu, baru 30 sampel.
Cold start pada run beban bergantung pada kondisi awal (lingkungan yang masih hangat dari pemanasan atau ulangan sebelumnya),
jadi bandingkan **p50/p95**, bukan max/p99 pada run beban; cold start diukur oleh E5.

**Konfigurasi 128 MB tetap masuk E2.** Error atau ekor latency yang muncul *karena konfigurasinya* adalah hasil RQ2, bukan alasan
membuangnya; laporkan tingkat error per konfigurasi bersama biaya. Tetapi jangan menyimpulkan dari pilot 30 detik: pada durasi
sependek itu cold start mendominasi p95. Dan bedakan penyebab error lewat `error_samples` di keluaran `collect_metrics.py`
(contoh pesan dari log): `Task timed out` = timeout; `signal: killed` / `Runtime.ExitError` = kehabisan memori (OOM; cek
`maxMemoryMB` mendekati memory yang dikonfigurasi); `Traceback` = exception aplikasi. Error akibat harness (token kedaluwarsa,
`setup()` gagal) harus diperbaiki dan run diulang; error akibat konfigurasi dilaporkan apa adanya.
Bila perlu, jalankan ulang `collect_metrics.py` pada run pilot yang sudah ada (log masih tersimpan selama stack hidup).

**Membaca hasil E2.** Latency ujung ke ujung (k6) didominasi round-trip jaringan ke Sydney dan akan hampir sama antar-konfigurasi.
Pembanding utama E2 adalah sisi server dan biaya: durasi Lambda p50/p95/p99 (tabel di keluaran `collect_metrics.py` /
`lambda_reports`), `IntegrationLatency`, dan `usd_per_1000_successful_requests` (`cost_model.py run`, setelah `prices.json` diisi).
Jangan menyimpulkan dari satu run; laporkan median dan rentang tiga ulangan. Cold start diukur terpisah lewat E5.

### 4b. Analisis setelah E2 selesai (tanpa AWS; semua dari folder `results/`)
```
python experiments/compare.py E2 --plan experiments/results/plan-E2.json     # pemeriksaan + median + RENTANG + x86 vs arm
python experiments/cost_model.py run-all --exp E2                             # biaya tiap run (butuh prices.json terisi) + porsi komponen
python experiments/compare.py E2                                              # ulangi: kolom usd_per_1000 kini terisi
python experiments/summarize_e5.py                                            # cold start sisi server (init, durasi cold, penalti)
python experiments/compare.py E2 --functions 128                              # durasi/cold start/memori per fungsi pada 128 MB
```
Cara membaca (dan apa yang BOLEH dikatakan di laporan):
- **Pembanding utama RQ2** = biaya per 1.000 request **sukses** vs latency sisi server, bukan latency ujung ke ujung. Kolom
  `client_*` dan `e2e_*` memuat jaringan/TLS ke Sydney (E5 membuka koneksi baru tiap request) dan tidak berpola terhadap memory.
- **Selisih di dalam rentang min..maks antar-ulangan tidak bermakna.** x86_64 vs arm64 hanya boleh disebut berbeda bila rentangnya
  terpisah (`compare.py` menandainya); dengan 3 vs 3 ulangan itu pun hanya petunjuk (~10% terjadi karena kebetulan).
- **Diskon arm64 hanya berlaku pada komponen durasi Lambda.** Lihat `lambda_duration_pct` dari `cost_model.py run-all`: bila porsinya
  kecil, penghematan total kecil walau diskon per GB-detik besar. Jangan menulis "30% lebih murah" tanpa angka `usd_per_1000`.
- **Penyebab error 128 MB belum terbukti.** `error_samples` kosong **tidak** membuktikan timeout (timeout meninggalkan baris
  `Task timed out`, dan kueri mencarinya). Periksa `--functions 128`: durasi maks ≈ timeout fungsi (5 s untuk `public-catalog`,
  10 s lainnya) → timeout; `maxMemMB` ≈ 128 → kehabisan memori. Pernyataan di laporan harus dibatasi: "pada konfigurasi timeout dan
  kode saat ini (inisialisasi lambat)". Menemukan penyebab pasti butuh deploy ulang 128 MB dan membaca log mentah (log ikut terhapus
  bersama stack). Menaikkan timeout atau inisialisasi eager adalah perubahan yang harus menjadi eksperimen terpisah.
- Cek peringatan `TUMPANG TINDIH` dari `compare.py`: jendela metrik antar-run yang beririsan mencampur invokasi dan biaya.

### 4c. Pelajaran dari E2 (perbaikan harness v0.6) — baca sebelum sesi berikutnya
1. **Data menumpuk antar-run membias biaya dan latency katalog.** Semua run memakai tanggal jadwal yang sama, sehingga
   `GET /schedules?date=…` dan verifikasi integritas membaca makin banyak data tiap run (RRU DynamoDB per request naik monoton
   2,3× dari blok 2 ke blok 8; Spearman = 1,00 terhadap urutan waktu). Akibatnya **peringkat biaya total mengikuti urutan waktu**,
   bukan konfigurasi. v0.6: `run_k6.py` memakai **tanggal unik per run** (`--service-date auto`), dan `verify_integrity.py`
   memakai `GET /admin/queues?scheduleId=` (butuh deploy backend v0.6). `compare.py` memperingatkan korelasi RRU–waktu.
2. **Bandingkan memory/arsitektur dengan biaya khusus Lambda**, bukan biaya total: kolom `lam_ex_admin` (durasi Lambda per 1.000
   request, tanpa `AdminQueuesFn`/`AdminMasterFn`). DynamoDB dan API Gateway tidak bergantung pada konfigurasi Lambda.
   Untuk jalur tulis gunakan durasi `QueuesFn`; durasi `PublicCatalogFn` ikut membesar bila daftar jadwal menumpuk.
3. **Verifikasi integritas yang gagal = TIDAK terverifikasi**, bukan valid. Pada 128 MB `GET /admin/queues` timeout 10 detik
   (membaca ±5.000 tiket yang menumpuk). `compare.py` menandainya `[GAGAL]`; jangan menyebut data itu valid.
4. **Metrik CloudWatch bisa tidak lengkap pada run pertama stack baru** (indeks metrik belum terbentuk saat `list-metrics`):
   API Gateway Count = 0, WRU ≈ 3. `compare.py` kini menandai `TIDAK LENGKAP` (API Gateway Count < 90% dari request k6).
   Perbaiki tanpa stack, selama metrik masih ada (±15 hari resolusi 1 menit):
   ```
   python experiments/collect_metrics.py --run-dir experiments/results/<run-id> --refresh
   python experiments/cost_model.py run-all --exp E2
   ```
   `--refresh` hanya memanggil CloudWatch memakai resource yang tersimpan di `metrics.json`; laporan Lambda dari Logs Insights
   dipertahankan. Bila hasilnya tetap nol, data itu hilang: kecualikan run tersebut dari analisis biaya, jangan diimputasi.
5. **Tarif arm64 lebih murah 20% per GB-detik** (lihat `prices.json`), tetapi biaya durasi nyata turun 24–30% karena arm64 juga
   lebih cepat. Terhadap tagihan total (durasi hanya 5–11%) penghematannya sekitar 1–3%.
6. Run lebih awal pada konfigurasi lain **tidak dapat dibandingkan** untuk metrik yang bergantung ukuran data. Itulah mengapa
   urutan acak penting, dan mengapa konfirmasi akhir sebaiknya dijalankan dengan harness v0.6.

### 4d. Daftar periksa sesi E1 + E3 (konfigurasi tetap 512 MB / x86_64)
Stack lama sudah terhapus, jadi ulangi dari README utama: kunci SSM (langkah 1), `sam build` lalu `sam deploy` (backend v0.6), dan
admin Cognito (langkah 3). Lalu:
```
sam deploy --no-confirm-changeset --no-fail-on-empty-changeset --parameter-overrides LambdaMemory=512 LambdaArchitecture=x86_64
python scripts/smoke_test.py ...  &&  python scripts/ws_smoke_test.py ...  &&  python experiments/seed/seed.py ...
python experiments/plan.py E1 --reps 3 --seed 42            # 4 level x 3 ulangan, diacak penuh (tanpa deploy ulang)
python experiments/run_k6.py --exp E1 --script full-journey --vus <N> --rep <R> --api <ApiUrl> --memory 512 --arch x86_64 \
       --lambda-quota <K> --stack <nama-stack> --collect     # 100 VU: tambahkan --ramp 60s (kuota Lambda rendah)
python experiments/compare.py E1 --plan experiments/results/plan-E1.json
python experiments/plan.py E3 --reps 3 --seed 42            # lalu e3_realtime.py per baris (bagian 6)
python experiments/cost_model.py run-all --exp E1           # biaya per request yang bersih: tanggal unik, RRU stabil
```
- Set `CLIENT_ID`, `ADMIN_USER`, `ADMIN_PASSWORD` (jangan `--admin-token` tetap; sesi > 60 menit).
- `--ramp`, `--steady`, `--think-*`, `--mix`, dan `--quota` **harus identik di semua run E1**; `compare.py E1` menolak bila tidak.
- Run pertama pada stack baru sering kehilangan metrik karena indeks CloudWatch belum terbentuk. `run_k6.py --collect` kini menunggu
  (`--refresh-wait`, default 240 s) lalu mengambil ulang otomatis; bila masih `TIDAK LENGKAP`, jalankan `collect_metrics.py --refresh`.
- Perkiraan waktu: E1 12 run ≈ 2 jam; E3 18 run ≈ 3,6 jam. Pecah menjadi dua sesi pada stack yang sama (biaya diam ≈ 0) atau
  dua hari; hapus stack + parameter SSM setelah semuanya selesai.
- Cek sebelum mulai: sisa kredit/masa berlaku paket akun, AWS Budget, dan kuota Lambda terapan (catat di `--lambda-quota`).

## 5. E5 — cold start (RQ1/RQ2)
`e5_coldstart.py` mengubah env var `COLDSTART_NONCE` agar execution environment baru dibuat, mengirim **satu** request,
lalu membaca `Init Duration` dari baris REPORT. Hasil: `e5.json` (init, durasi, billed, e2e cold vs warm).
- Tampilkan **cold dan warm terpisah**; jangan merata-ratakan (distribusi bimodal).
- Cold start efektif = `Init Duration` (impor modul) + **kelebihan durasi pada invokasi pertama**. Di kode ini klien DynamoDB
  (boto3) dan kunci token dari SSM dibuat *lambat* pada request pertama (`handlers/deps.py`), jadi pekerjaan itu terhitung di
  `Duration` invokasi pertama, bukan di `Init Duration`. Laporkan ketiganya: `init_ms`, `duration_ms_cold` (bandingkan dengan
  durasi warm), dan `e2e_cold_ms`. Hipotesis: pada memory kecil, memuat model boto3 memakan beberapa detik karena CPU kecil;
  periksa dengan membandingkan `duration_ms_cold` antar-memory. (Memindahkan pembuatan klien ke tingkat modul akan mengubah
  jawabannya — itu perubahan kode dan harus menjadi eksperimen terpisah, jangan di tengah E2.)
- Fungsi `queues` ikut memuat kunci token dari SSM; `public-catalog` tidak. Selisihnya adalah pengamatan tambahan.
- Pada load test, rasio cold start = `coldStarts / invocations` di `metrics.json → lambda_reports`.
- Sampel yang dilewati (REPORT tak muncul dalam 90 detik) dihitung di `skipped`; jangan diisi manual.

## 6. E3 — WebSocket vs polling (RQ3)
**Konfigurasi Lambda dikunci pada baseline (512 MB, x86_64) untuk SEMUA run E3**; jangan menjalankannya pada konfigurasi E2 lain.
Skenario sama untuk tiga mekanisme; 20 siklus × (call-next, start, complete), jeda 10 detik (= ~10 menit):
```
python experiments/e3_realtime.py --mode ws     --clients 20 --api <ApiUrl> --ws <WebSocketUrl> --stack <nama-stack> --rep 1
python experiments/e3_realtime.py --mode poll5  --clients 20 --api <ApiUrl> --stack <nama-stack> --rep 1
python experiments/e3_realtime.py --mode poll10 --clients 20 --api <ApiUrl> --stack <nama-stack> --rep 1
```
Ulangi dengan `--clients 50` dan 3 ulangan (urutan: `plan.py E3`). Lalu `collect_metrics.py --run-dir <folder>` untuk
`MessageCount`/`ConnectCount` (WebSocket) atau `Count` (HTTP polling).
- Latency = dari aksi admin dikirim sampai klien **mengetahui** perubahan. Untuk WebSocket ±1 detik (jalur Streams → Lambda);
  untuk polling terbatas interval (rata-rata ≈ setengah interval).
- `missed` = perubahan yang tak teramati sampai akhir; `owner_ticket` dihitung bila keadaan ≥ keadaan baru (polling yang
  melewati keadaan antara tetap dianggap tahu).
- Cocokkan `counts.messages_received` (klien) dengan `MessageCount` CloudWatch; selisih besar = ada pesan hilang atau
  koneksi admin ikut menerima.
- Polling meniru aplikasi biasa: 2 request per klien per tick.

## 7. E4 — biaya dan proyeksi (RQ4)
```
python experiments/collect_metrics.py --run-dir experiments/results/<run-id> --stack <nama-stack>     # bila belum otomatis
python experiments/cost_model.py run --run-dir experiments/results/<run-id>                            # biaya satu run + USD/1.000 request sukses
python experiments/cost_model.py project --cost-per-1000 <hasil run> --requests-per-ticket <R> --ws-clients 20 \
       --events-per-ticket 4 --connected-minutes 30 --tickets-per-day 100 1000 10000
```
- Biaya dihitung dari **metrik dan harga daftar**, bukan tagihan. Validasi dengan Billing/Cost Explorer setelah ±1 hari
  (data tertunda); beda wajar bila free tier/kredit aktif.
- Periksa apakah fase **INIT** Lambda ditagih pada runtime dan tanggal eksperimenmu (kebijakan berubah pada 2025). Bila
  perlu tambahkan `--add-init` dan bandingkan dengan tagihan.
- `R` (request per tiket) **harus kamu definisikan dan tulis di laporan**. Contoh: 2 (katalog) + 1 (pesan) + 2 (lihat tiket)
  + 4 (aksi admin) = 9. `--cost-per-1000` berasal dari bauran E1, jadi sebutkan bahwa itu rata-rata.
- Biaya pembanding server selalu aktif adalah **model** dari AWS Pricing Calculator (`always_on_reference`). Laporkan titik
  impas sebagai rentang terhadap asumsi-asumsi itu, bukan satu angka pasti.

## 8. Struktur hasil
```
experiments/results/<run-id>/
  run.json          parameter, versi k6, commit, jendela waktu (dipakai collect_metrics)
  k6.log            keluaran k6 utuh          k6-summary.json   statistik k6 per operasi
  integrity.json    nomor ganda / kuota / gap  metrics.json      CloudWatch + Logs Insights + totals
  cost.json         hasil cost_model run       e3.json, e3_latencies.csv   (E3)      e5.json   (E5)
```
Salin ringkasan tiap run ke `run-log.md` (template tersedia). Jangan commit `results/*.json` bila berisi data akun.

## 9. Daftar periksa & jebakan
- [ ] Hanya **satu** eksperimen berjalan pada satu waktu (concurrency dan DynamoDB dipakai bersama).
- [ ] Urutan dari `plan.py`; tiap run punya `run.json` dan `integrity.json` dengan `ok: true`.
- [ ] Kuota Lambda terapan dicatat di `--lambda-quota`; tidak mencampur hasil antar-kuota.
- [ ] `throttled_responses` > 0 bukan "error aplikasi": laporkan terpisah (bagian 13.5/18.6).
- [ ] `verify_integrity` membaca banyak data; berjalan **setelah** jendela metrik (otomatis di `run_k6.py`).
- [ ] Respons `GET /admin/queues` dibatasi ±6 MB (Lambda): untuk run yang menerbitkan puluhan ribu tiket, integritas
      tidak dapat diverifikasi lewat endpoint itu — kecilkan durasi atau kuota.
- [ ] Hapus stack + parameter SSM setelah sesi; cek AWS Budget.
- [ ] Jangan menyimpulkan "serverless lebih murah/cepat" di luar konfigurasi, region (Sydney), pola beban, kuota, dan periode yang diuji.

## 10. Pemecahan masalah
| Gejala | Kemungkinan | Tindakan |
|---|---|---|
| k6 `setup()` gagal 401/403 | token kedaluwarsa / user bukan group `admin` | login ulang; `admin-add-user-to-group` |
| banyak 503 pada ramp-up | kuota concurrency / cold start massal | `--ramp 60s`, kurangi VU, atau mode arrival |
| `409 QUOTA_FULL` di k6 | kuota jadwal uji kecil | `--quota 100000` (default) |
| `integrity.ok = false` dan `duplicate_numbers > 0` | **bug serius** | hentikan; simpan log; jangan lanjut eksperimen |
| `metrics.json` kosong | data CloudWatch belum tersedia | tunggu 3–5 menit, jalankan ulang `collect_metrics.py` |
| E5: banyak sampel dilewati | log terlambat / izin `logs:FilterLogEvents` | naikkan waktu tunggu, cek IAM |
| E3 `missed` besar pada ws | koneksi diputus (idle 10 menit / maks 2 jam) atau broadcaster throttle | periksa `Throttles` broadcaster; ulangi |
