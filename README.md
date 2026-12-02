# TrendPilot

**Versi: v1.2** · riwayat perubahan di [CHANGELOG.md](CHANGELOG.md)

Aplikasi DikodeWorks untuk **analisis tren media sosial** (hashtag & konten viral), **saran konten berbasis AI**, dan **penjadwalan posting multi-platform** — TikTok, Instagram, YouTube, Facebook, X, Threads.

- **Backend:** n8n (self-host di Dokploy)
- **Database:** PostgreSQL (Dokploy), schema `trendpilot`
- **AI:** lewat 9router (mulai Milestone 2)
- **Dashboard:** vibe-coded, membaca data lewat webhook API n8n
- **Prinsip data:** hanya sumber gratis

## Status

| Milestone | Isi | Status |
|---|---|---|
| **M1 — Collect + Analyze** | Tarik data tren, skor & ranking hashtag, API tren | ✅ repo ini |
| M2 — Suggest | Ide konten, caption, hashtag dari tren teratas (AI via 9router) | ⏳ |
| M3 — Schedule + Publish | Antrean & posting serentak/terpisah ke 6 platform | ⏳ |
| **M1b — Dashboard Admin** | Login username/password + 2FA email, RBAC, kelola pengguna/peran/workspace/watchlist/platform, audit log | ✅ repo ini |
| M4 — Dashboard pelanggan | Tampilan saran konten & jadwal posting untuk pelanggan | ⏳ |

## Struktur

```
VERSION             nomor versi aktif (sumber tunggal)
CHANGELOG.md        riwayat perubahan per versi
db/
  schema.sql        tabel, fungsi tp_ingest / tp_compute_trends / tp_cleanup, view v_trends_latest
  seed.sql          contoh watchlist + config platform
  auth.sql          pengguna, peran & izin (RBAC), OTP email, sesi, audit log, fungsi tp_api
workflows/
  TrendPilot.json   SATU workflow n8n berisi 6 blok:
                    [YT]  Collect YouTube — search keyword + chart mostPopular (tiap 6 jam)
                    [IG]  Collect Instagram — hashtag → top_media (tiap 12 jam)
                    [TH]  Collect Threads — keyword_search (tiap 6 jam)
                    [IN]  Ingest — webhook untuk TikTok / X / Facebook
                    [AN]  Analyze — skor tren tiap jam + cleanup harian
                    [API] Trends — GET tren terbaru (API key, untuk sistem lain)
                    [AU]  Auth — login + kirim OTP email, verifikasi OTP
                    [ADM] Admin API — semua aksi dashboard (RBAC)
dashboard/
  index.html        dashboard admin (1 file, tanpa build)
  config.js         alamat API (API_BASE)
  Dockerfile        nginx untuk deploy di Dokploy (env TP_API_BASE)
docs/
  arsitektur.md     alur data & rumus skor
  sumber-data.md    sumber gratis per platform, kuota, izin yang dibutuhkan
  ingest-api.md     format request webhook ingest
  admin-api.md      alur login & 2FA, model RBAC, daftar action API admin
```

Semua blok berada dalam satu workflow, tetapi setiap trigger tetap berjalan sebagai eksekusi terpisah. Jika satu blok gagal, blok lain tidak ikut terhenti. Semua logika data ada di Postgres (`tp_ingest`, `tp_compute_trends`), jadi workflow n8n tetap tipis: **ambil → normalisasi → `SELECT tp_ingest(...)`**.

## Setup

1. **Database**
   ```bash
   psql "$DATABASE_URL" -f db/schema.sql
   # edit db/seed.sql dulu (ig_user_id, keyword), lalu:
   psql "$DATABASE_URL" -f db/seed.sql
   psql "$DATABASE_URL" -f db/auth.sql
   # buat superadmin pertama:
   psql "$DATABASE_URL" -c "SELECT trendpilot.tp_bootstrap_superadmin('admin', 'email-anda@domain.com', 'PasswordKuat123');"
   ```
2. **Credential di n8n** (Settings → Credentials):

   | Nama credential | Tipe | Isi |
   |---|---|---|
   | TrendPilot Postgres | Postgres | koneksi DB Dokploy |
   | YouTube API Key | Query Auth | name `key`, value = API key Google Cloud (YouTube Data API v3) |
   | Meta Graph Token | Query Auth | name `access_token`, value = long-lived token akun IG Professional |
   | Threads Token | Query Auth | name `access_token`, value = long-lived Threads token |
   | TrendPilot API Key | Header Auth | name `X-API-Key`, value = secret acak |
   | TrendPilot Gmail | Gmail OAuth2 | akun Gmail pengirim kode OTP (mis. akun gateway DikodeWorks) |

3. **Import workflow**: n8n → *Import from File* → `workflows/TrendPilot.json`.
4. **Pasang credential** di setiap node Postgres, HTTP Request, dan Webhook (file JSON sengaja tidak membawa ID credential). Nama node diberi awalan blok (`YT ·`, `IG ·`, …) supaya mudah dicari.
5. **Uji per blok**: klik kanan trigger blok → *Execute step* / tombol ▶ pada trigger (YT, IG, TH), lalu jalankan trigger blok AN, lalu cek:
   ```bash
   curl -H "X-API-Key: <secret>" "https://<n8n>/webhook/trendpilot/trends?platform=youtube&limit=10"
   ```
6. **Aktifkan** workflow TrendPilot (satu toggle untuk semua blok).
7. **Dashboard admin** — deploy folder `dashboard/` di Dokploy (Application → Dockerfile, env `TP_API_BASE=https://<n8n>/webhook/trendpilot`), atau cukup isi `config.js` lalu host di mana saja. Login dengan superadmin dari langkah 1 → OTP masuk ke email. Detail: `docs/admin-api.md`. Timezone workflow sudah diset `Asia/Jakarta`.

## Jadwal

| Blok | Cron | Catatan |
|---|---|---|
| YT | `5 */6 * * *` | ±20 keyword × 101 unit × 4 = ±8.100 unit/hari (kuota 10.000) |
| IG | `20 */12 * * *` | maks 30 hashtag unik / 7 hari |
| TH | `35 */6 * * *` | 15 keyword × 4 × 7 = 420 query / 7 hari (batas 500) |
| AN | `50 * * * *` | top 50 hashtag per platform |
| AN (cleanup) | `0 3 * * *` | snapshot 30 hari, skor & log 90 hari |
