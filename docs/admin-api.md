# Dashboard Admin — Auth, 2FA & RBAC

## Alur login

```
Dashboard                    n8n (blok AU)                     Postgres
   │ POST /auth/login ─────▶ tp_auth_login(user, pass) ───────▶ cek bcrypt, lockout,
   │ {username,password}          │                              buat OTP 6 digit (hash bcrypt)
   │                              ├─ Gmail (send) ───────▶ email user / otp_email
   │ ◀── {challenge_id, sent_to}  │   (kode TIDAK ikut di respons)
   │ POST /auth/verify ────▶ tp_auth_verify(challenge, kode) ─▶ token acak 256-bit
   │ ◀── {token, user}                                          (disimpan sebagai SHA-256)
   │ POST /admin  Authorization: Bearer <token>
   │ {action, payload} ────▶ tp_api(token, action, payload) ──▶ cek sesi → izin → aksi
```

| Proteksi | Nilai default (tabel `app_settings`, bisa diubah dari menu Pengaturan) |
|---|---|
| Password | bcrypt (cost 10), min. 8 karakter, wajib huruf + angka |
| Lockout | 5× salah password → terkunci 15 menit |
| OTP | 6 digit, berlaku 5 menit, maks. 5× salah, sekali pakai, OTP lama otomatis batal saat login ulang |
| Sesi | 12 jam, token disimpan sebagai hash; logout / reset password / nonaktif = sesi dicabut |
| Pesan error | "Username atau password salah" untuk user tidak ada maupun password salah (tidak membocorkan username) |
| Password awal | user baru & hasil reset **wajib ganti password** sebelum bisa memakai fitur lain |
| Audit | login sukses/gagal, OTP gagal, akses ditolak, dan semua perubahan data dicatat di `audit_log` |

**Email tujuan OTP:** setiap pengguna punya kolom `otp_email`. Kosong = OTP ke email pengguna sendiri. Diisi = OTP dikirim ke email tersebut (misal email admin untuk akun bersama/staf, atau email atasan).

## Model RBAC

```
permissions ──< role_permissions >── roles ──< user_roles >── users ──> workspaces
```

Izin pengguna = gabungan izin dari semua perannya.

| Izin | superadmin | admin | editor | viewer |
|---|:-:|:-:|:-:|:-:|
| `trends.read`: ringkasan, tren, log koleksi, daftar platform | ✓ | ✓ | ✓ | ✓ |
| `watchlist.read` | ✓ | ✓ | ✓ | ✓ |
| `watchlist.write` | ✓ | ✓ | ✓ | |
| `users.read`: pengguna, peran, workspace | ✓ | ✓ | | |
| `users.write`: tambah/ubah pengguna, reset password, buka kunci | ✓ | ✓ | | |
| `audit.read` | ✓ | ✓ | | |
| `roles.manage` | ✓ | | | |
| `workspaces.manage` | ✓ | | | |
| `platforms.manage` (khusus DikodeWorks) | ✓ | | | |
| `settings.manage` | ✓ | | | |
| `scope.all`: lintas semua workspace + watchlist global | ✓ | | | |

Peran `superadmin` adalah peran sistem (tidak bisa diubah/dihapus). Peran lain bisa diubah, dan peran baru bisa dibuat dari menu **Peran & Izin**.

### Aturan keamanan (ditegakkan di database, bukan hanya di UI)

1. **Tanpa `scope.all`**, semua data dibatasi ke workspace pengguna: daftar pengguna, watchlist (ditambah watchlist global yang hanya bisa dibaca), audit log, dan workspace.
2. **Anti-eskalasi:** pengguna hanya bisa memberi peran/izin yang **ia miliki sendiri**, dan tidak bisa mengubah pengguna/peran yang hak aksesnya lebih tinggi.
3. Tidak bisa menonaktifkan akun sendiri atau mengubah peran sendiri.
4. Minimal harus selalu ada **1 superadmin aktif**.
5. Peran yang masih dipakai pengguna tidak bisa dihapus.

## Daftar action `POST /webhook/trendpilot/admin`

Body: `{ "action": "...", "payload": { ... } }`, header `Authorization: Bearer <token>`.
Respons selalu `{ "ok": true, ... }` atau `{ "ok": false, "error": "..." }` (+ `auth:false` jika sesi habis, `forbidden:true` jika izin kurang).

| Action | Izin | Payload |
|---|---|---|
| `me`, `logout` | – | – |
| `password.change` | – | `old_password, new_password` |
| `overview` | trends.read | – |
| `trends.list` | trends.read | `platform?, q?, limit?` |
| `runs.list` | trends.read | `limit?` |
| `platforms.list` | trends.read | – |
| `platforms.save` | platforms.manage | `code, name, collector, enabled, config` |
| `watchlist.list` | watchlist.read | `platform?` |
| `watchlist.save` | watchlist.write | `id?, platform, term, term_type, region, active, workspace_id?` |
| `watchlist.delete` | watchlist.write | `id` |
| `users.list` | users.read | – |
| `users.save` | users.write | `id?, username, full_name, email, otp_email, workspace_id?, active, roles[], password (baru)` |
| `users.reset_password` | users.write | `id, password` |
| `users.unlock` | users.write | `id` |
| `roles.list` | users.read | – |
| `roles.save` | roles.manage | `id?, code (baru), name, description, permissions[]` |
| `roles.delete` | roles.manage | `id` |
| `workspaces.list` | users.read | – |
| `workspaces.save` | workspaces.manage | `id?, name` |
| `settings.list` / `settings.save` | settings.manage | `key, value` |
| `audit.list` | audit.read | `q?, limit?` |

## Hal yang perlu diketahui

- **Riwayat eksekusi n8n:** body webhook login berisi password dan node email berisi kode OTP. Karena itu workflow TrendPilot diset **tidak menyimpan data eksekusi sukses**. Eksekusi yang error tetap tersimpan untuk debugging, dan bisa saja memuat data tersebut. Batasi akses ke n8n hanya untuk tim inti.
- **CORS:** webhook auth/admin memakai `Allowed Origins = *`. Setelah domain dashboard pasti, ganti dengan domain itu, atau letakkan dashboard dan n8n di domain yang sama lewat reverse proxy.
- **Rate limit per IP** belum ada. Lockout berlaku per akun. Untuk produksi, tambahkan rate limit di Traefik/Dokploy untuk path `/webhook/trendpilot/auth/*`.
- Token disimpan di `sessionStorage` (hilang saat tab ditutup).
