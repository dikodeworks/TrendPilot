# Changelog TrendPilot

Format versi: `vMAJOR.MINOR`. Setiap perubahan menaikkan versi dan dicatat di sini.
Versi juga tercantum di: `VERSION`, `README.md`, dashboard (sidebar & halaman login),
catatan "Daftar Isi" di workflow n8n, dan `app_settings.app_version` di database.

## v1.2 — 2026-12-02
- **Dashboard admin** (`dashboard/`): login username + password, 2FA kode OTP via email,
  menu menyesuaikan izin (Ringkasan, Tren, Watchlist, Log Koleksi, Pengguna, Peran & Izin,
  Workspace, Platform, Pengaturan, Audit Log, Profil). Deploy via Dockerfile (nginx) di Dokploy.
- **Auth & RBAC** (`db/auth.sql`): pengguna, peran, izin, workspace scoping, anti-eskalasi,
  lockout, OTP sekali pakai, sesi berbasis token, audit log, `email tujuan OTP` per pengguna.
- **Workflow n8n**: blok baru **AU** (login + verify OTP) dan **ADM** (API dashboard).
  Pengiriman OTP memakai **node Gmail**. Data eksekusi sukses tidak disimpan.
- Dokumen: `docs/admin-api.md`.

## v1.1 — 2026-12-02
- Semua workflow digabung menjadi **satu file** `workflows/TrendPilot.json`, dikelompokkan
  per blok (YT, IG, TH, IN, AN, API) dengan sticky note dan awalan nama node.

## v1.0 — 2026-12-02
- Milestone 1 (Collect + Analyze): schema Postgres (`tp_ingest`, `tp_compute_trends`,
  `tp_cleanup`, `v_trends_latest`), collector YouTube / Instagram / Threads,
  webhook ingest untuk TikTok / X / Facebook, analisis skor tren tiap jam, API tren.
