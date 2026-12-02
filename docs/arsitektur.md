# Arsitektur TrendPilot — Milestone 1

```
            ┌────────────── n8n (Dokploy) ───────────────┐
 YouTube ──▶│ TP-Collect-YouTube   ┐                     │
 Instagram ▶│ TP-Collect-Instagram ├─▶ tp_ingest() ──────┼─▶ content_items
 Threads ──▶│ TP-Collect-Threads   ┘        │            │   metric_snapshots
 TikTok/X/FB│                               │            │   collect_runs
 (Apify/CSV)▶ TP-Ingest (webhook) ──────────┘            │
            │                                            │
            │ TP-Analyze (tiap jam) ─▶ tp_compute_trends()┼─▶ trend_scores
            │                                            │   v_trends_latest
 Dashboard ◀┼─ TP-API-Trends (GET webhook) ◀─────────────┘
            └────────────────────────────────────────────┘
```

## Model data

| Tabel | Isi |
|---|---|
| `platforms` | 6 platform, `enabled`, `collector` (`api`/`ingest`), `config` jsonb. Hanya DikodeWorks yang menambah baris. |
| `workspaces` | pelanggan (dipakai penuh di M4) |
| `watchlist` | keyword/hashtag per platform; `workspace_id NULL` = daftar global |
| `content_items` | 1 baris per post/video; `hashtags[]`, `matched_terms[]`, `sources[]`, metrik terakhir, `engagement` (kolom generated) |
| `metric_snapshots` | metrik setiap kali item terlihat → velocity |
| `collect_runs` | log tiap panggilan ingest |
| `trend_scores` | hasil ranking per batch `computed_at` |

`engagement = likes + 2·comments + 3·shares + 0,01·views`

## Kontrak `tp_ingest(platform, source, rows)`

Semua collector menghasilkan item `{ platform, source, rows: [...] }` lalu memanggil:

```sql
SELECT * FROM trendpilot.tp_ingest($1, $2, $3::jsonb);
```

Field per row: `external_id` (wajib), `url`, `author`, `title`, `body`, `hashtags[]`, `matched_term`, `media_type`, `published_at`, `views`, `likes`, `comments`, `shares`, `raw`.

- Upsert berdasarkan `(platform, external_id)`; metrik yang `null` tidak menimpa nilai lama.
- `matched_terms` dan `sources` digabung (item yang sama bisa muncul dari beberapa keyword).
- Hashtag dinormalisasi: huruf kecil, tanpa `#`.
- Menulis snapshot metrik, log `collect_runs`, dan memperbarui `watchlist.last_collected_at` (dipakai untuk rotasi keyword).

## Rumus skor (`tp_compute_trends`, window 24 jam)

| Komponen | Definisi | Bobot |
|---|---|---|
| engagement | total engagement item hashtag yang terlihat dalam 24 jam | 0,35 × ln(1+x) |
| velocity | kenaikan engagement antar-snapshot dalam 24 jam | 0,35 × ln(1+x) |
| posts | jumlah post terbit dalam 24 jam | 0,20 × ln(1+x) |
| growth | (posts 24 jam − posts 24 jam sebelumnya) / max(sebelumnya,1), dibatasi −1…5 | 0,10 × x |

Ranking dihitung per platform (top 50). Skor antar-platform **tidak** dibandingkan langsung karena ketersediaan metrik berbeda (mis. Threads tanpa engagement).

Bobot sengaja disimpan di SQL agar mudah di-tuning tanpa mengubah workflow.

## Catatan teknis

- Node HTTP memakai `onError: continueRegularOutput` + retry 2×: satu keyword gagal tidak menghentikan run.
- Kode normalisasi memakai pairing item (`$('Ambil watchlist').item`) untuk tahu keyword asal.
- Rotasi: watchlist diurutkan `last_collected_at NULLS FIRST` + `LIMIT`, sehingga watchlist yang lebih panjang dari kuota tetap tergilir.
- Fungsi diuji di PostgreSQL 16 (upsert, merge term, velocity, ranking, cleanup).
