# TrendPilot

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
| M4 — Dashboard & Admin | UI pelanggan, kelola workspace/watchlist, admin platform (khusus DikodeWorks) | ⏳ |

## Struktur

```
db/
  schema.sql        tabel, fungsi tp_ingest / tp_compute_trends / tp_cleanup, view v_trends_latest
  seed.sql          contoh watchlist + config platform
workflows/          ekspor JSON n8n (import langsung)
  TP-Collect-YouTube.json     search keyword + chart mostPopular (tiap 6 jam)
  TP-Collect-Instagram.json   hashtag → top_media (tiap 12 jam)
  TP-Collect-Threads.json     keyword_search (tiap 6 jam)
  TP-Ingest.json              webhook untuk TikTok / X / Facebook (& sumber lain)
  TP-Analyze.json             skor tren tiap jam + cleanup harian
  TP-API-Trends.json          GET tren terbaru untuk dashboard
docs/
  arsitektur.md     alur data & rumus skor
  sumber-data.md    sumber gratis per platform, kuota, izin yang dibutuhkan
  ingest-api.md     format request webhook ingest
```

Semua logika data ada di Postgres (`tp_ingest`, `tp_compute_trends`), jadi workflow n8n tetap tipis: **ambil → normalisasi → `SELECT tp_ingest(...)`**.

## Setup

1. **Database**
   ```bash
   psql "$DATABASE_URL" -f db/schema.sql
   # edit db/seed.sql dulu (ig_user_id, keyword), lalu:
   psql "$DATABASE_URL" -f db/seed.sql
   ```
2. **Credential di n8n** (Settings → Credentials):

   | Nama credential | Tipe | Isi |
   |---|---|---|
   | TrendPilot Postgres | Postgres | koneksi DB Dokploy |
   | YouTube API Key | Query Auth | name `key`, value = API key Google Cloud (YouTube Data API v3) |
   | Meta Graph Token | Query Auth | name `access_token`, value = long-lived token akun IG Professional |
   | Threads Token | Query Auth | name `access_token`, value = long-lived Threads token |
   | TrendPilot API Key | Header Auth | name `X-API-Key`, value = secret acak |

3. **Import workflow**: n8n → *Import from File* → pilih tiap file di `workflows/`.
4. **Pasang credential** di setiap node Postgres, HTTP Request, dan Webhook (file JSON sengaja tidak membawa ID credential).
5. **Uji manual** tiap collector (*Execute workflow*), lalu jalankan TP-Analyze, lalu cek:
   ```bash
   curl -H "X-API-Key: <secret>" "https://<n8n>/webhook/trendpilot/trends?platform=youtube&limit=10"
   ```
6. **Aktifkan** semua workflow. Timezone workflow sudah diset `Asia/Jakarta`.

## Jadwal

| Workflow | Cron | Catatan |
|---|---|---|
| TP-Collect-YouTube | `5 */6 * * *` | ±20 keyword × 101 unit × 4 = ±8.100 unit/hari (kuota 10.000) |
| TP-Collect-Instagram | `20 */12 * * *` | maks 30 hashtag unik / 7 hari |
| TP-Collect-Threads | `35 */6 * * *` | 15 keyword × 4 × 7 = 420 query / 7 hari (batas 500) |
| TP-Analyze | `50 * * * *` | top 50 hashtag per platform |
| TP-Analyze (cleanup) | `0 3 * * *` | snapshot 30 hari, skor & log 90 hari |
