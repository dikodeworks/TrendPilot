# Sumber data gratis per platform

> Batasan & syarat API sering berubah. Cek ulang dokumentasi resmi sebelum produksi.

| Platform | Jalur M1 | Sumber | Yang didapat | Batas / syarat utama |
|---|---|---|---|---|
| **YouTube** | API | YouTube Data API v3 `search.list` + `videos.list`, chart `mostPopular` | judul, deskripsi, hashtag, views, likes, comments | Kuota default 10.000 unit/hari; search = 100 unit, videos = 1 unit. Cukup API key. |
| **Instagram** | API | Graph API `ig_hashtag_search` → `/{hashtag}/top_media` | caption, hashtag, likes, comments, permalink | Akun IG Professional terhubung ke Facebook Page; izin *Instagram Public Content Access* (App Review); **30 hashtag unik / 7 hari**. Username pembuat tidak diberikan. |
| **Threads** | API | Threads API `keyword_search` | teks, username, permalink, waktu | Izin `threads_keyword_search` (App Review untuk post publik); **500 query / 7 hari**. Tidak ada like/reply untuk post orang lain → skor berbasis volume. |
| **TikTok** | Ingest | Apify free tier (TikTok scraper), ekspor manual, ekstensi browser → `TP-Ingest` | deskripsi, hashtag, views, likes, comments, shares | Research API hanya untuk akademik; Creative Center tidak punya API resmi. Kredit gratis Apify terbatas tiap bulan. |
| **X** | Ingest | Apify free tier / ekspor manual → `TP-Ingest` | teks, hashtag, metrik publik | API tier gratis praktis hanya untuk posting (tidak ada search). |
| **Facebook** | Ingest | ekspor manual / Apify → `TP-Ingest` | teks, hashtag, reaksi | Pencarian konten publik butuh izin *Page Public Content Access* (App Review ketat). |

## Konsekuensi untuk produk

- Kualitas tren paling kuat untuk **YouTube** dan **Instagram**, sedangkan **Threads** cukup untuk mengukur volume.
- TikTok, X, dan Facebook bergantung pada jalur ingest. Ini perlu disampaikan jujur kepada pelanggan (mis. ditandai "data parsial" di dashboard).
- Untuk posting (M3), API resmi tiap platform tetap gratis, tapi ada syaratnya sendiri (mis. TikTok Content Posting API butuh audit aplikasi agar post bisa publik).

## Langkah persiapan akun

1. **Google Cloud**: buat project → aktifkan *YouTube Data API v3* → buat API key (batasi ke API itu).
2. **Meta for Developers**: buat app tipe Business → tambahkan produk Instagram Graph API → hubungkan IG Professional ke Facebook Page → ajukan *Instagram Public Content Access* → buat long-lived token → isi `ig_user_id` di `platforms.config`.
3. **Threads**: di app Meta yang sama tambahkan use case Threads → ajukan `threads_basic` + `threads_keyword_search` → buat long-lived token (berlaku 60 hari, perlu di-refresh. Workflow refresh token direncanakan di M3).
