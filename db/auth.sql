-- =====================================================================
-- TrendPilot v1.2 — Auth, 2FA email & Role-Based Access Control (RBAC)
-- Jalankan SETELAH schema.sql:   psql "$DATABASE_URL" -f db/auth.sql
-- Aman dijalankan ulang (idempotent).
--
-- Alur login:
--   1. tp_auth_login(username, password)  -> buat OTP 6 digit, n8n kirim ke email
--   2. tp_auth_verify(challenge_id, kode) -> token sesi (Bearer)
--   3. tp_api(token, action, payload)     -> semua aksi dashboard, dicek izinnya
--
-- Superadmin pertama:
--   SELECT trendpilot.tp_bootstrap_superadmin('admin', 'admin@domain.com', 'PasswordKuat123');
-- =====================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;
SET search_path TO trendpilot, public;

-- ---------------------------------------------------------------------
-- Pengaturan aplikasi
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS app_settings (
  key          text PRIMARY KEY,
  value        text NOT NULL,
  description  text
);
INSERT INTO app_settings (key, value, description) VALUES
  ('app_name',         'TrendPilot',                         'Nama aplikasi di email & dashboard'),
  ('mail_from',        'TrendPilot <noreply@dikode.works>',  'Cadangan bila memakai node SMTP. Node Gmail mengirim dari akun Gmail yang terhubung.'),
  ('session_hours',    '12',  'Lama sesi login (jam)'),
  ('otp_minutes',      '5',   'Masa berlaku kode OTP (menit)'),
  ('otp_max_attempts', '5',   'Maksimal salah input OTP per kode'),
  ('login_max_fail',   '5',   'Salah password sebelum akun dikunci'),
  ('lock_minutes',     '15',  'Lama akun terkunci (menit)')
ON CONFLICT (key) DO NOTHING;

-- Versi skema database. Selalu ditimpa saat file ini dijalankan (jangan diubah manual).
INSERT INTO app_settings (key, value, description)
VALUES ('app_version', '1.2', 'Versi skema database TrendPilot (otomatis, jangan diubah)')
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, description = EXCLUDED.description;

-- ---------------------------------------------------------------------
-- RBAC: permissions -> roles -> users
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS permissions (
  code         text PRIMARY KEY,
  description  text NOT NULL
);

CREATE TABLE IF NOT EXISTS roles (
  id           bigserial PRIMARY KEY,
  code         text NOT NULL UNIQUE CHECK (code ~ '^[a-z0-9_]{2,30}$'),
  name         text NOT NULL,
  description  text,
  is_system    boolean NOT NULL DEFAULT false,
  created_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS role_permissions (
  role_id     bigint NOT NULL REFERENCES roles(id) ON DELETE CASCADE,
  permission  text   NOT NULL REFERENCES permissions(code) ON DELETE CASCADE,
  PRIMARY KEY (role_id, permission)
);

CREATE TABLE IF NOT EXISTS users (
  id                    bigserial PRIMARY KEY,
  username              text NOT NULL UNIQUE CHECK (username ~ '^[a-z0-9._-]{3,40}$'),
  full_name             text,
  email                 text NOT NULL CHECK (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  otp_email             text CHECK (otp_email IS NULL OR otp_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  workspace_id          uuid REFERENCES workspaces(id) ON DELETE SET NULL,
  password_hash         text NOT NULL,
  must_change_password  boolean NOT NULL DEFAULT true,
  active                boolean NOT NULL DEFAULT true,
  failed_attempts       int NOT NULL DEFAULT 0,
  locked_until          timestamptz,
  last_login_at         timestamptz,
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now()
);
COMMENT ON COLUMN users.otp_email IS 'Tujuan kode 2FA. NULL = email user sendiri; bisa diarahkan ke email admin/user lain.';

CREATE TABLE IF NOT EXISTS user_roles (
  user_id  bigint NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  role_id  bigint NOT NULL REFERENCES roles(id) ON DELETE CASCADE,
  PRIMARY KEY (user_id, role_id)
);

CREATE TABLE IF NOT EXISTS otp_challenges (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     bigint NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  code_hash   text NOT NULL,
  sent_to     text NOT NULL,
  attempts    int NOT NULL DEFAULT 0,
  expires_at  timestamptz NOT NULL,
  used_at     timestamptz,
  ip          text,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS otp_challenges_user ON otp_challenges (user_id, created_at DESC);

CREATE TABLE IF NOT EXISTS sessions (
  id            bigserial PRIMARY KEY,
  token_hash    text NOT NULL UNIQUE,
  user_id       bigint NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at    timestamptz NOT NULL DEFAULT now(),
  expires_at    timestamptz NOT NULL,
  last_seen_at  timestamptz NOT NULL DEFAULT now(),
  revoked_at    timestamptz,
  ip            text,
  user_agent    text
);
CREATE INDEX IF NOT EXISTS sessions_user ON sessions (user_id);

CREATE TABLE IF NOT EXISTS audit_log (
  id        bigserial PRIMARY KEY,
  at        timestamptz NOT NULL DEFAULT now(),
  user_id   bigint,
  username  text,
  action    text NOT NULL,
  target    text,
  detail    jsonb,
  ip        text
);
CREATE INDEX IF NOT EXISTS audit_log_at ON audit_log (at DESC);

-- ---------------------------------------------------------------------
-- Seed izin & peran bawaan
-- ---------------------------------------------------------------------
INSERT INTO permissions (code, description) VALUES
  ('trends.read',       'Melihat ringkasan, tren, dan log koleksi'),
  ('watchlist.read',    'Melihat watchlist'),
  ('watchlist.write',   'Menambah, mengubah, menghapus watchlist'),
  ('users.read',        'Melihat pengguna, peran, workspace'),
  ('users.write',       'Menambah/mengubah pengguna, reset password, buka kunci'),
  ('roles.manage',      'Membuat & mengubah peran beserta izinnya'),
  ('workspaces.manage', 'Membuat & mengubah workspace (pelanggan)'),
  ('platforms.manage',  'Mengelola platform media sosial (khusus DikodeWorks)'),
  ('settings.manage',   'Mengubah pengaturan aplikasi'),
  ('audit.read',        'Melihat audit log'),
  ('scope.all',         'Akses lintas semua workspace & watchlist global')
ON CONFLICT (code) DO UPDATE SET description = EXCLUDED.description;

INSERT INTO roles (code, name, description, is_system) VALUES
  ('superadmin', 'Super Admin', 'Tim DikodeWorks — akses penuh semua workspace', true),
  ('admin',      'Admin',       'Admin workspace — kelola pengguna & watchlist di workspace-nya', false),
  ('editor',     'Editor',      'Kelola watchlist & lihat tren', false),
  ('viewer',     'Viewer',      'Hanya melihat tren & watchlist', false)
ON CONFLICT (code) DO NOTHING;

-- superadmin selalu mendapat SEMUA izin
INSERT INTO role_permissions (role_id, permission)
SELECT r.id, p.code FROM roles r CROSS JOIN permissions p WHERE r.code = 'superadmin'
ON CONFLICT DO NOTHING;

-- izin awal peran lain (hanya jika peran belum punya izin sama sekali)
INSERT INTO role_permissions (role_id, permission)
SELECT r.id, x.perm
FROM roles r
JOIN (VALUES
  ('admin',  'trends.read'), ('admin', 'watchlist.read'), ('admin', 'watchlist.write'),
  ('admin',  'users.read'),  ('admin', 'users.write'),    ('admin', 'audit.read'),
  ('editor', 'trends.read'), ('editor', 'watchlist.read'), ('editor', 'watchlist.write'),
  ('viewer', 'trends.read'), ('viewer', 'watchlist.read')
) AS x(role_code, perm) ON x.role_code = r.code
WHERE NOT EXISTS (SELECT 1 FROM role_permissions rp WHERE rp.role_id = r.id)
ON CONFLICT DO NOTHING;

-- =====================================================================
-- Helper
-- =====================================================================
CREATE OR REPLACE FUNCTION _tp_setting(p_key text, p_default text DEFAULT NULL)
RETURNS text LANGUAGE sql STABLE SET search_path = trendpilot, public AS $$
  SELECT coalesce((SELECT value FROM app_settings WHERE key = p_key), p_default)
$$;

CREATE OR REPLACE FUNCTION _tp_perms(p_uid bigint)
RETURNS text[] LANGUAGE sql STABLE SET search_path = trendpilot, public AS $$
  SELECT coalesce(array_agg(DISTINCT rp.permission ORDER BY rp.permission), '{}')
  FROM user_roles ur JOIN role_permissions rp ON rp.role_id = ur.role_id
  WHERE ur.user_id = p_uid
$$;

CREATE OR REPLACE FUNCTION _tp_roles_perms(p_roles text[])
RETURNS text[] LANGUAGE sql STABLE SET search_path = trendpilot, public AS $$
  SELECT coalesce(array_agg(DISTINCT rp.permission), '{}')
  FROM roles r JOIN role_permissions rp ON rp.role_id = r.id
  WHERE r.code = ANY (p_roles)
$$;

CREATE OR REPLACE FUNCTION _tp_mask_email(p_email text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT left(split_part(p_email, '@', 1), 2) || '***@' || split_part(p_email, '@', 2)
$$;

CREATE OR REPLACE FUNCTION _tp_hash_token(p_token text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = trendpilot, public AS $$
  SELECT encode(digest(p_token, 'sha256'), 'hex')
$$;

CREATE OR REPLACE FUNCTION _tp_otp_code()
RETURNS text LANGUAGE sql VOLATILE SET search_path = trendpilot, public AS $$
  SELECT lpad(((get_byte(b,0)::bigint << 24 | get_byte(b,1) << 16 | get_byte(b,2) << 8 | get_byte(b,3)) % 1000000)::text, 6, '0')
  FROM (SELECT gen_random_bytes(4) AS b) x
$$;

CREATE OR REPLACE FUNCTION _tp_check_password(p_password text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_password IS NULL OR length(p_password) < 8 THEN
    RAISE EXCEPTION 'Password minimal 8 karakter';
  END IF;
  IF p_password !~ '[A-Za-z]' OR p_password !~ '[0-9]' THEN
    RAISE EXCEPTION 'Password harus mengandung huruf dan angka';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION _tp_audit(p_uid bigint, p_username text, p_action text, p_target text, p_detail jsonb, p_ip text)
RETURNS void LANGUAGE sql SET search_path = trendpilot, public AS $$
  INSERT INTO audit_log (user_id, username, action, target, detail, ip)
  VALUES (p_uid, p_username, p_action, p_target, p_detail, p_ip)
$$;

CREATE OR REPLACE FUNCTION _tp_user_json(p_uid bigint)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = trendpilot, public AS $$
  SELECT jsonb_build_object(
    'id', u.id, 'username', u.username, 'full_name', u.full_name,
    'email', u.email, 'otp_email', u.otp_email,
    'workspace_id', u.workspace_id, 'workspace_name', w.name,
    'active', u.active, 'must_change_password', u.must_change_password,
    'locked', coalesce(u.locked_until > now(), false),
    'last_login_at', u.last_login_at, 'created_at', u.created_at,
    'roles', coalesce((SELECT jsonb_agg(r.code ORDER BY r.code)
                       FROM user_roles ur JOIN roles r ON r.id = ur.role_id
                       WHERE ur.user_id = u.id), '[]'::jsonb),
    'permissions', to_jsonb(_tp_perms(u.id)))
  FROM users u LEFT JOIN workspaces w ON w.id = u.workspace_id
  WHERE u.id = p_uid
$$;

CREATE OR REPLACE FUNCTION _tp_superadmin_guard()
RETURNS void LANGUAGE plpgsql SET search_path = trendpilot, public AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM users u
                 JOIN user_roles ur ON ur.user_id = u.id
                 JOIN roles r ON r.id = ur.role_id
                 WHERE r.code = 'superadmin' AND u.active) THEN
    RAISE EXCEPTION 'Minimal harus ada 1 superadmin aktif';
  END IF;
END;
$$;

-- =====================================================================
-- Bootstrap superadmin pertama (hanya jika belum ada superadmin)
-- =====================================================================
CREATE OR REPLACE FUNCTION tp_bootstrap_superadmin(p_username text, p_email text, p_password text)
RETURNS jsonb LANGUAGE plpgsql SET search_path = trendpilot, public AS $$
DECLARE v_id bigint;
BEGIN
  IF EXISTS (SELECT 1 FROM user_roles ur JOIN roles r ON r.id = ur.role_id WHERE r.code = 'superadmin') THEN
    RAISE EXCEPTION 'Superadmin sudah ada. Tambah pengguna lewat dashboard.';
  END IF;
  PERFORM _tp_check_password(p_password);
  INSERT INTO users (username, full_name, email, password_hash, must_change_password)
  VALUES (lower(trim(p_username)), 'Super Admin', lower(trim(p_email)), crypt(p_password, gen_salt('bf', 10)), false)
  RETURNING id INTO v_id;
  INSERT INTO user_roles (user_id, role_id) SELECT v_id, id FROM roles WHERE code = 'superadmin';
  PERFORM _tp_audit(v_id, lower(trim(p_username)), 'bootstrap', 'user:' || v_id, NULL, NULL);
  RETURN jsonb_build_object('ok', true, 'user_id', v_id);
END;
$$;

-- =====================================================================
-- Langkah 1: username + password  ->  OTP
-- Output berisi otp_code: HANYA untuk node Send Email di n8n,
-- jangan pernah diteruskan ke respons webhook.
-- =====================================================================
CREATE OR REPLACE FUNCTION tp_auth_login(p_username text, p_password text, p_ip text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SET search_path = trendpilot, public AS $$
DECLARE
  u        users%ROWTYPE;
  v_code   text;
  v_cid    uuid;
  v_to     text;
  v_min    int := _tp_setting('otp_minutes', '5')::int;
  v_fail   int := _tp_setting('login_max_fail', '5')::int;
  v_lock   int := _tp_setting('lock_minutes', '15')::int;
  c_generic constant text := 'Username atau password salah';
BEGIN
  SELECT * INTO u FROM users WHERE username = lower(trim(coalesce(p_username, ''))) FOR UPDATE;

  IF NOT FOUND THEN
    PERFORM crypt(coalesce(p_password, ''), gen_salt('bf', 10));   -- samakan waktu respons
    PERFORM _tp_audit(NULL, lower(trim(coalesce(p_username, ''))), 'login.fail', NULL, '{"reason":"unknown_user"}', p_ip);
    RETURN jsonb_build_object('ok', false, 'error', c_generic);
  END IF;

  IF u.locked_until IS NOT NULL AND u.locked_until > now() THEN
    RETURN jsonb_build_object('ok', false, 'error',
      format('Akun terkunci sementara. Coba lagi dalam %s menit.', ceil(extract(epoch FROM u.locked_until - now()) / 60)));
  END IF;

  IF u.password_hash <> crypt(coalesce(p_password, ''), u.password_hash) THEN
    UPDATE users SET
      failed_attempts = CASE WHEN failed_attempts + 1 >= v_fail THEN 0 ELSE failed_attempts + 1 END,
      locked_until    = CASE WHEN failed_attempts + 1 >= v_fail THEN now() + make_interval(mins => v_lock) ELSE locked_until END
    WHERE id = u.id;
    PERFORM _tp_audit(u.id, u.username, 'login.fail', NULL, '{"reason":"bad_password"}', p_ip);
    RETURN jsonb_build_object('ok', false, 'error', c_generic);
  END IF;

  IF NOT u.active THEN
    PERFORM _tp_audit(u.id, u.username, 'login.fail', NULL, '{"reason":"inactive"}', p_ip);
    RETURN jsonb_build_object('ok', false, 'error', 'Akun nonaktif. Hubungi admin.');
  END IF;

  UPDATE users SET failed_attempts = 0, locked_until = NULL WHERE id = u.id;
  UPDATE otp_challenges SET used_at = now() WHERE user_id = u.id AND used_at IS NULL;

  v_code := _tp_otp_code();
  v_to   := coalesce(u.otp_email, u.email);
  INSERT INTO otp_challenges (user_id, code_hash, sent_to, expires_at, ip)
  VALUES (u.id, crypt(v_code, gen_salt('bf', 6)), v_to, now() + make_interval(mins => v_min), p_ip)
  RETURNING id INTO v_cid;

  PERFORM _tp_audit(u.id, u.username, 'login.otp_sent', NULL, jsonb_build_object('to', _tp_mask_email(v_to)), p_ip);

  RETURN jsonb_build_object(
    'ok', true,
    'challenge_id', v_cid,
    'otp_code', v_code,
    'otp_email', v_to,
    'sent_to', _tp_mask_email(v_to),
    'expires_minutes', v_min,
    'full_name', coalesce(u.full_name, u.username),
    'username', u.username,
    'app_name', _tp_setting('app_name', 'TrendPilot'),
    'mail_from', _tp_setting('mail_from', 'TrendPilot <noreply@example.com>'));
END;
$$;

-- =====================================================================
-- Langkah 2: verifikasi OTP  ->  token sesi
-- =====================================================================
CREATE OR REPLACE FUNCTION tp_auth_verify(p_challenge text, p_code text, p_ip text DEFAULT NULL, p_user_agent text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SET search_path = trendpilot, public AS $$
DECLARE
  c        otp_challenges%ROWTYPE;
  v_cid    uuid;
  v_max    int := _tp_setting('otp_max_attempts', '5')::int;
  v_hours  int := _tp_setting('session_hours', '12')::int;
  v_token  text;
  v_exp    timestamptz;
  v_user   text;
BEGIN
  BEGIN
    v_cid := p_challenge::uuid;
  EXCEPTION WHEN others THEN
    RETURN jsonb_build_object('ok', false, 'restart', true, 'error', 'Sesi verifikasi tidak valid, silakan login ulang');
  END;

  SELECT * INTO c FROM otp_challenges WHERE id = v_cid FOR UPDATE;
  IF NOT FOUND OR c.used_at IS NOT NULL OR c.expires_at < now() THEN
    RETURN jsonb_build_object('ok', false, 'restart', true, 'error', 'Kode sudah kedaluwarsa, silakan login ulang');
  END IF;

  IF c.code_hash <> crypt(regexp_replace(coalesce(p_code, ''), '\s', '', 'g'), c.code_hash) THEN
    UPDATE otp_challenges SET attempts = attempts + 1,
           used_at = CASE WHEN attempts + 1 >= v_max THEN now() END
    WHERE id = c.id;
    SELECT username INTO v_user FROM users WHERE id = c.user_id;
    PERFORM _tp_audit(c.user_id, v_user, 'login.otp_fail', NULL, NULL, p_ip);
    IF c.attempts + 1 >= v_max THEN
      RETURN jsonb_build_object('ok', false, 'restart', true, 'error', 'Terlalu banyak percobaan, silakan login ulang');
    END IF;
    RETURN jsonb_build_object('ok', false, 'error', 'Kode salah', 'remaining', v_max - c.attempts - 1);
  END IF;

  UPDATE otp_challenges SET used_at = now() WHERE id = c.id;

  IF NOT EXISTS (SELECT 1 FROM users WHERE id = c.user_id AND active) THEN
    RETURN jsonb_build_object('ok', false, 'restart', true, 'error', 'Akun nonaktif. Hubungi admin.');
  END IF;

  v_token := encode(gen_random_bytes(32), 'hex');
  v_exp   := now() + make_interval(hours => v_hours);
  INSERT INTO sessions (token_hash, user_id, expires_at, ip, user_agent)
  VALUES (_tp_hash_token(v_token), c.user_id, v_exp, p_ip, left(p_user_agent, 300));
  UPDATE users SET last_login_at = now() WHERE id = c.user_id RETURNING username INTO v_user;
  PERFORM _tp_audit(c.user_id, v_user, 'login.success', NULL, NULL, p_ip);

  RETURN jsonb_build_object('ok', true, 'token', v_token, 'expires_at', v_exp, 'user', _tp_user_json(c.user_id));
END;
$$;

-- =====================================================================
-- Langkah 3: API dashboard
--   tp_api(token, action, payload, ip) -> jsonb {ok, ...}
--   Setiap action dipetakan ke 1 izin. Business rule anti-eskalasi:
--   - pengguna hanya bisa memberi peran/izin yang ia miliki sendiri
--   - tanpa scope.all, semua data dibatasi ke workspace pengguna
-- =====================================================================
CREATE OR REPLACE FUNCTION tp_api(p_token text, p_action text, p_payload jsonb DEFAULT '{}'::jsonb, p_ip text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SET search_path = trendpilot, public AS $$
DECLARE
  s          record;
  p          jsonb := coalesce(p_payload, '{}'::jsonb);
  v_uid      bigint;
  v_uname    text;
  v_ws       uuid;
  v_perms    text[];
  v_all      boolean;
  v_need     text;
  v_res      jsonb;
  v_id       bigint;
  v_wsid     uuid;
  v_roles    text[];
  v_list     text[];
  v_limit    int := least(greatest(coalesce(nullif(p->>'limit', '')::int, 50), 1), 500);
  t          record;
  v_con      text;
BEGIN
  -- ---------- autentikasi sesi ----------
  SELECT se.id AS sid, u.id AS uid, u.username, u.workspace_id, u.must_change_password
    INTO s
  FROM sessions se JOIN users u ON u.id = se.user_id
  WHERE se.token_hash = _tp_hash_token(coalesce(p_token, ''))
    AND se.revoked_at IS NULL AND se.expires_at > now() AND u.active;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'auth', false, 'error', 'Sesi berakhir, silakan login ulang');
  END IF;

  UPDATE sessions SET last_seen_at = now() WHERE id = s.sid;
  v_uid := s.uid; v_uname := s.username; v_ws := s.workspace_id;
  v_perms := _tp_perms(v_uid);
  v_all := 'scope.all' = ANY (v_perms);

  -- ---------- otorisasi ----------
  v_need := CASE p_action
    WHEN 'me'                THEN ''
    WHEN 'logout'            THEN ''
    WHEN 'password.change'   THEN ''
    WHEN 'overview'          THEN 'trends.read'
    WHEN 'trends.list'       THEN 'trends.read'
    WHEN 'runs.list'         THEN 'trends.read'
    WHEN 'platforms.list'    THEN 'trends.read'
    WHEN 'platforms.save'    THEN 'platforms.manage'
    WHEN 'watchlist.list'    THEN 'watchlist.read'
    WHEN 'watchlist.save'    THEN 'watchlist.write'
    WHEN 'watchlist.delete'  THEN 'watchlist.write'
    WHEN 'users.list'        THEN 'users.read'
    WHEN 'users.save'        THEN 'users.write'
    WHEN 'users.reset_password' THEN 'users.write'
    WHEN 'users.unlock'      THEN 'users.write'
    WHEN 'roles.list'        THEN 'users.read'
    WHEN 'roles.save'        THEN 'roles.manage'
    WHEN 'roles.delete'      THEN 'roles.manage'
    WHEN 'workspaces.list'   THEN 'users.read'
    WHEN 'workspaces.save'   THEN 'workspaces.manage'
    WHEN 'settings.list'     THEN 'settings.manage'
    WHEN 'settings.save'     THEN 'settings.manage'
    WHEN 'audit.list'        THEN 'audit.read'
  END;

  IF v_need IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Aksi tidak dikenal: ' || coalesce(p_action, ''));
  END IF;
  IF v_need <> '' AND NOT (v_need = ANY (v_perms)) THEN
    PERFORM _tp_audit(v_uid, v_uname, 'denied', p_action, NULL, p_ip);
    RETURN jsonb_build_object('ok', false, 'forbidden', true, 'error', 'Akses ditolak (butuh izin ' || v_need || ')');
  END IF;
  IF s.must_change_password AND p_action NOT IN ('me', 'logout', 'password.change') THEN
    RETURN jsonb_build_object('ok', false, 'must_change_password', true, 'error', 'Silakan ganti password terlebih dahulu');
  END IF;

  -- ---------- aksi ----------
  CASE p_action

  WHEN 'me' THEN
    v_res := jsonb_build_object('user', _tp_user_json(v_uid), 'app_name', _tp_setting('app_name', 'TrendPilot'),
                                'db_version', _tp_setting('app_version', '?'));

  WHEN 'logout' THEN
    UPDATE sessions SET revoked_at = now() WHERE id = s.sid;
    PERFORM _tp_audit(v_uid, v_uname, 'logout', NULL, NULL, p_ip);
    v_res := '{}';

  WHEN 'password.change' THEN
    SELECT password_hash INTO t FROM users WHERE id = v_uid;
    IF t.password_hash <> crypt(coalesce(p->>'old_password', ''), t.password_hash) THEN
      RAISE EXCEPTION 'Password lama salah';
    END IF;
    IF p->>'old_password' = p->>'new_password' THEN
      RAISE EXCEPTION 'Password baru harus berbeda';
    END IF;
    PERFORM _tp_check_password(p->>'new_password');
    UPDATE users SET password_hash = crypt(p->>'new_password', gen_salt('bf', 10)),
                     must_change_password = false, updated_at = now()
    WHERE id = v_uid;
    UPDATE sessions SET revoked_at = now() WHERE user_id = v_uid AND id <> s.sid AND revoked_at IS NULL;
    PERFORM _tp_audit(v_uid, v_uname, 'password.change', 'user:' || v_uid, NULL, p_ip);
    v_res := jsonb_build_object('user', _tp_user_json(v_uid));

  -- ===== Tren =====
  WHEN 'overview' THEN
    v_res := jsonb_build_object(
      'platforms', (SELECT coalesce(jsonb_agg(jsonb_build_object(
          'code', pl.code, 'name', pl.name, 'enabled', pl.enabled, 'collector', pl.collector,
          'items_total', (SELECT count(*) FROM content_items c WHERE c.platform = pl.code),
          'items_24h',   (SELECT count(*) FROM content_items c WHERE c.platform = pl.code AND c.last_seen_at > now() - interval '24 hours'),
          'last_run',    (SELECT max(r.ran_at) FROM collect_runs r WHERE r.platform = pl.code)) ORDER BY pl.code), '[]')
        FROM platforms pl),
      'top', (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.platform, x.rank), '[]')
              FROM (SELECT platform, rank, term, score, posts_24h, growth FROM v_trends_latest WHERE rank <= 5) x),
      'counts', jsonb_build_object(
        'users',     (SELECT count(*) FROM users u WHERE u.active AND (v_all OR u.workspace_id = v_ws)),
        'watchlist', (SELECT count(*) FROM watchlist w WHERE w.active AND (v_all OR w.workspace_id = v_ws OR w.workspace_id IS NULL)),
        'runs_24h',  (SELECT count(*) FROM collect_runs WHERE ran_at > now() - interval '24 hours'),
        'items_24h', (SELECT count(*) FROM content_items WHERE last_seen_at > now() - interval '24 hours')),
      'trends_at', (SELECT max(computed_at) FROM trend_scores));

  WHEN 'trends.list' THEN
    v_res := jsonb_build_object('items', (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.platform, x.rank), '[]')
      FROM (SELECT platform, rank, term, score, posts_24h, posts_prev_24h, growth,
                   engagement_24h, velocity_24h, sample_urls, computed_at
            FROM v_trends_latest
            WHERE coalesce(p->>'platform', '') IN ('', platform)
              AND (coalesce(p->>'q', '') = '' OR term ILIKE '%' || (p->>'q') || '%')
            ORDER BY platform, rank LIMIT v_limit) x));

  WHEN 'runs.list' THEN
    v_res := jsonb_build_object('items', (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.ran_at DESC), '[]')
      FROM (SELECT * FROM collect_runs ORDER BY ran_at DESC LIMIT v_limit) x));

  -- ===== Platform =====
  WHEN 'platforms.list' THEN
    v_res := jsonb_build_object('items', (SELECT coalesce(jsonb_agg(jsonb_build_object(
        'code', code, 'name', name, 'enabled', enabled, 'collector', collector,
        'config', CASE WHEN 'platforms.manage' = ANY (v_perms) THEN config ELSE '{}'::jsonb END) ORDER BY code), '[]')
      FROM platforms));

  WHEN 'platforms.save' THEN
    IF coalesce(p->>'code', '') !~ '^[a-z0-9_]{2,30}$' THEN RAISE EXCEPTION 'Kode platform tidak valid'; END IF;
    IF jsonb_typeof(coalesce(p->'config', '{}'::jsonb)) <> 'object' THEN RAISE EXCEPTION 'Config harus objek JSON'; END IF;
    INSERT INTO platforms (code, name, enabled, collector, config)
    VALUES (p->>'code', coalesce(nullif(p->>'name', ''), p->>'code'), coalesce((p->>'enabled')::boolean, true),
            coalesce(nullif(p->>'collector', ''), 'ingest'), coalesce(p->'config', '{}'::jsonb))
    ON CONFLICT (code) DO UPDATE SET
      name = coalesce(nullif(p->>'name', ''), platforms.name),
      enabled = coalesce((p->>'enabled')::boolean, platforms.enabled),
      collector = coalesce(nullif(p->>'collector', ''), platforms.collector),
      config = coalesce(p->'config', platforms.config);
    PERFORM _tp_audit(v_uid, v_uname, 'platforms.save', 'platform:' || (p->>'code'), p - 'config', p_ip);
    v_res := '{}';

  -- ===== Watchlist =====
  WHEN 'watchlist.list' THEN
    v_res := jsonb_build_object('items', (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.platform, x.term), '[]')
      FROM (SELECT w.id, w.platform, w.term, w.term_type, w.region, w.active, w.workspace_id,
                   coalesce(ws.name, 'Global') AS workspace_name, w.last_collected_at, w.created_at
            FROM watchlist w LEFT JOIN workspaces ws ON ws.id = w.workspace_id
            WHERE (v_all OR w.workspace_id = v_ws OR w.workspace_id IS NULL)
              AND coalesce(p->>'platform', '') IN ('', w.platform)) x));

  WHEN 'watchlist.save', 'watchlist.delete' THEN
    v_id := nullif(p->>'id', '')::bigint;
    IF v_id IS NOT NULL THEN
      SELECT * INTO t FROM watchlist WHERE id = v_id;
      IF NOT FOUND THEN RAISE EXCEPTION 'Watchlist tidak ditemukan'; END IF;
      IF NOT v_all AND t.workspace_id IS DISTINCT FROM v_ws THEN RAISE EXCEPTION 'Akses ditolak untuk watchlist ini'; END IF;
    END IF;
    IF p_action = 'watchlist.delete' THEN
      IF v_id IS NULL THEN RAISE EXCEPTION 'id wajib diisi'; END IF;
      DELETE FROM watchlist WHERE id = v_id;
    ELSE
      v_wsid := CASE WHEN v_all THEN nullif(p->>'workspace_id', '')::uuid ELSE v_ws END;
      IF NOT v_all AND v_ws IS NULL THEN RAISE EXCEPTION 'Akun Anda belum terhubung ke workspace'; END IF;
      IF v_id IS NULL THEN
        INSERT INTO watchlist (workspace_id, platform, term, term_type, region, active)
        VALUES (v_wsid, p->>'platform', lower(trim(leading '#' from trim(p->>'term'))),
                coalesce(nullif(p->>'term_type', ''), 'keyword'), upper(coalesce(nullif(p->>'region', ''), 'ID')),
                coalesce((p->>'active')::boolean, true))
        RETURNING id INTO v_id;
      ELSE
        UPDATE watchlist SET
          workspace_id = CASE WHEN v_all THEN v_wsid ELSE workspace_id END,
          platform  = coalesce(nullif(p->>'platform', ''), platform),
          term      = coalesce(lower(trim(leading '#' from trim(nullif(p->>'term', '')))), term),
          term_type = coalesce(nullif(p->>'term_type', ''), term_type),
          region    = upper(coalesce(nullif(p->>'region', ''), region)),
          active    = coalesce((p->>'active')::boolean, active)
        WHERE id = v_id;
      END IF;
    END IF;
    PERFORM _tp_audit(v_uid, v_uname, p_action, 'watchlist:' || v_id, p, p_ip);
    v_res := jsonb_build_object('id', v_id);

  -- ===== Pengguna =====
  WHEN 'users.list' THEN
    v_res := jsonb_build_object('items', (SELECT coalesce(jsonb_agg(_tp_user_json(u.id) ORDER BY u.username), '[]')
      FROM users u WHERE v_all OR u.workspace_id = v_ws));

  WHEN 'users.save' THEN
    v_id := nullif(p->>'id', '')::bigint;
    IF NOT v_all AND v_ws IS NULL THEN RAISE EXCEPTION 'Akun Anda belum terhubung ke workspace'; END IF;

    IF p ? 'roles' THEN
      v_roles := ARRAY(SELECT DISTINCT jsonb_array_elements_text(p->'roles') ORDER BY 1);
      IF EXISTS (SELECT 1 FROM unnest(v_roles) c WHERE c NOT IN (SELECT code FROM roles)) THEN
        RAISE EXCEPTION 'Ada peran yang tidak dikenal';
      END IF;
      IF NOT (_tp_roles_perms(v_roles) <@ v_perms) THEN
        RAISE EXCEPTION 'Tidak boleh memberi peran dengan izin melebihi izin Anda';
      END IF;
    END IF;
    v_wsid := CASE WHEN v_all THEN nullif(p->>'workspace_id', '')::uuid ELSE v_ws END;

    IF v_id IS NULL THEN
      PERFORM _tp_check_password(p->>'password');
      INSERT INTO users (username, full_name, email, otp_email, workspace_id, active, password_hash, must_change_password)
      VALUES (lower(trim(p->>'username')), nullif(trim(p->>'full_name'), ''), lower(trim(p->>'email')),
              nullif(lower(trim(p->>'otp_email')), ''), v_wsid, coalesce((p->>'active')::boolean, true),
              crypt(p->>'password', gen_salt('bf', 10)), true)
      RETURNING id INTO v_id;
      INSERT INTO user_roles (user_id, role_id) SELECT v_id, r.id FROM roles r WHERE r.code = ANY (coalesce(v_roles, '{}'));
    ELSE
      SELECT * INTO t FROM users WHERE id = v_id FOR UPDATE;
      IF NOT FOUND THEN RAISE EXCEPTION 'Pengguna tidak ditemukan'; END IF;
      IF NOT v_all AND t.workspace_id IS DISTINCT FROM v_ws THEN RAISE EXCEPTION 'Akses ditolak untuk pengguna ini'; END IF;
      IF NOT (_tp_perms(v_id) <@ v_perms) THEN RAISE EXCEPTION 'Tidak bisa mengubah pengguna dengan hak lebih tinggi'; END IF;
      IF v_id = v_uid THEN
        IF coalesce((p->>'active')::boolean, true) = false THEN RAISE EXCEPTION 'Tidak bisa menonaktifkan akun sendiri'; END IF;
        IF v_roles IS NOT NULL AND v_roles IS DISTINCT FROM ARRAY(
             SELECT r.code FROM user_roles ur JOIN roles r ON r.id = ur.role_id WHERE ur.user_id = v_uid ORDER BY 1) THEN
          RAISE EXCEPTION 'Tidak bisa mengubah peran akun sendiri';
        END IF;
      END IF;
      UPDATE users SET
        username     = coalesce(lower(trim(nullif(p->>'username', ''))), username),
        full_name    = CASE WHEN p ? 'full_name' THEN nullif(trim(p->>'full_name'), '') ELSE full_name END,
        email        = coalesce(lower(trim(nullif(p->>'email', ''))), email),
        otp_email    = CASE WHEN p ? 'otp_email' THEN nullif(lower(trim(p->>'otp_email')), '') ELSE otp_email END,
        workspace_id = CASE WHEN v_all AND p ? 'workspace_id' THEN v_wsid ELSE workspace_id END,
        active       = coalesce((p->>'active')::boolean, active),
        updated_at   = now()
      WHERE id = v_id;
      IF v_roles IS NOT NULL AND v_id <> v_uid THEN
        DELETE FROM user_roles WHERE user_id = v_id;
        INSERT INTO user_roles (user_id, role_id) SELECT v_id, r.id FROM roles r WHERE r.code = ANY (v_roles);
      END IF;
      IF NOT coalesce((p->>'active')::boolean, true) THEN
        UPDATE sessions SET revoked_at = now() WHERE user_id = v_id AND revoked_at IS NULL;
      END IF;
    END IF;
    PERFORM _tp_superadmin_guard();
    PERFORM _tp_audit(v_uid, v_uname, 'users.save', 'user:' || v_id, p - 'password', p_ip);
    v_res := jsonb_build_object('user', _tp_user_json(v_id));

  WHEN 'users.reset_password', 'users.unlock' THEN
    v_id := nullif(p->>'id', '')::bigint;
    SELECT * INTO t FROM users WHERE id = v_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Pengguna tidak ditemukan'; END IF;
    IF NOT v_all AND t.workspace_id IS DISTINCT FROM v_ws THEN RAISE EXCEPTION 'Akses ditolak untuk pengguna ini'; END IF;
    IF NOT (_tp_perms(v_id) <@ v_perms) THEN RAISE EXCEPTION 'Tidak bisa mengubah pengguna dengan hak lebih tinggi'; END IF;
    IF p_action = 'users.reset_password' THEN
      IF v_id = v_uid THEN RAISE EXCEPTION 'Gunakan menu Profil untuk mengganti password sendiri'; END IF;
      PERFORM _tp_check_password(p->>'password');
      UPDATE users SET password_hash = crypt(p->>'password', gen_salt('bf', 10)), must_change_password = true,
                       failed_attempts = 0, locked_until = NULL, updated_at = now()
      WHERE id = v_id;
      UPDATE sessions SET revoked_at = now() WHERE user_id = v_id AND revoked_at IS NULL;
    ELSE
      UPDATE users SET failed_attempts = 0, locked_until = NULL, updated_at = now() WHERE id = v_id;
    END IF;
    PERFORM _tp_audit(v_uid, v_uname, p_action, 'user:' || v_id, NULL, p_ip);
    v_res := jsonb_build_object('user', _tp_user_json(v_id));

  -- ===== Peran & izin =====
  WHEN 'roles.list' THEN
    v_res := jsonb_build_object(
      'items', (SELECT coalesce(jsonb_agg(jsonb_build_object(
          'id', r.id, 'code', r.code, 'name', r.name, 'description', r.description, 'is_system', r.is_system,
          'permissions', coalesce((SELECT jsonb_agg(rp.permission ORDER BY rp.permission) FROM role_permissions rp WHERE rp.role_id = r.id), '[]'),
          'user_count', (SELECT count(*) FROM user_roles ur WHERE ur.role_id = r.id),
          'assignable', _tp_roles_perms(ARRAY[r.code]) <@ v_perms) ORDER BY r.id), '[]') FROM roles r),
      'permissions', (SELECT jsonb_agg(jsonb_build_object('code', code, 'description', description) ORDER BY code) FROM permissions));

  WHEN 'roles.save' THEN
    v_id := nullif(p->>'id', '')::bigint;
    v_list := ARRAY(SELECT DISTINCT jsonb_array_elements_text(coalesce(p->'permissions', '[]')));
    IF EXISTS (SELECT 1 FROM unnest(v_list) x WHERE x NOT IN (SELECT code FROM permissions)) THEN
      RAISE EXCEPTION 'Ada izin yang tidak dikenal';
    END IF;
    IF NOT (v_list <@ v_perms) THEN RAISE EXCEPTION 'Tidak boleh memberi izin yang tidak Anda miliki'; END IF;
    IF v_id IS NULL THEN
      INSERT INTO roles (code, name, description)
      VALUES (lower(trim(p->>'code')), coalesce(nullif(trim(p->>'name'), ''), p->>'code'), nullif(trim(p->>'description'), ''))
      RETURNING id INTO v_id;
    ELSE
      SELECT * INTO t FROM roles WHERE id = v_id;
      IF NOT FOUND THEN RAISE EXCEPTION 'Peran tidak ditemukan'; END IF;
      IF t.is_system THEN RAISE EXCEPTION 'Peran sistem tidak bisa diubah'; END IF;
      IF NOT (_tp_roles_perms(ARRAY[t.code]) <@ v_perms) THEN RAISE EXCEPTION 'Tidak bisa mengubah peran dengan hak lebih tinggi'; END IF;
      UPDATE roles SET name = coalesce(nullif(trim(p->>'name'), ''), name),
                       description = CASE WHEN p ? 'description' THEN nullif(trim(p->>'description'), '') ELSE description END
      WHERE id = v_id;
    END IF;
    DELETE FROM role_permissions WHERE role_id = v_id;
    INSERT INTO role_permissions (role_id, permission) SELECT v_id, unnest(v_list);
    PERFORM _tp_audit(v_uid, v_uname, 'roles.save', 'role:' || v_id, p, p_ip);
    v_res := jsonb_build_object('id', v_id);

  WHEN 'roles.delete' THEN
    v_id := nullif(p->>'id', '')::bigint;
    SELECT * INTO t FROM roles WHERE id = v_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Peran tidak ditemukan'; END IF;
    IF t.is_system THEN RAISE EXCEPTION 'Peran sistem tidak bisa dihapus'; END IF;
    IF EXISTS (SELECT 1 FROM user_roles WHERE role_id = v_id) THEN RAISE EXCEPTION 'Peran masih dipakai pengguna'; END IF;
    DELETE FROM roles WHERE id = v_id;
    PERFORM _tp_audit(v_uid, v_uname, 'roles.delete', 'role:' || t.code, NULL, p_ip);
    v_res := '{}';

  -- ===== Workspace =====
  WHEN 'workspaces.list' THEN
    v_res := jsonb_build_object('items', (SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', w.id, 'name', w.name, 'created_at', w.created_at,
        'user_count', (SELECT count(*) FROM users u WHERE u.workspace_id = w.id),
        'watchlist_count', (SELECT count(*) FROM watchlist x WHERE x.workspace_id = w.id)) ORDER BY w.name), '[]')
      FROM workspaces w WHERE v_all OR w.id = v_ws));

  WHEN 'workspaces.save' THEN
    IF coalesce(trim(p->>'name'), '') = '' THEN RAISE EXCEPTION 'Nama workspace wajib diisi'; END IF;
    v_wsid := nullif(p->>'id', '')::uuid;
    IF v_wsid IS NULL THEN
      INSERT INTO workspaces (name) VALUES (trim(p->>'name')) RETURNING id INTO v_wsid;
    ELSE
      IF NOT v_all AND v_wsid IS DISTINCT FROM v_ws THEN RAISE EXCEPTION 'Akses ditolak untuk workspace ini'; END IF;
      UPDATE workspaces SET name = trim(p->>'name') WHERE id = v_wsid;
    END IF;
    PERFORM _tp_audit(v_uid, v_uname, 'workspaces.save', 'workspace:' || v_wsid, p, p_ip);
    v_res := jsonb_build_object('id', v_wsid);

  -- ===== Pengaturan =====
  WHEN 'settings.list' THEN
    v_res := jsonb_build_object('items', (SELECT jsonb_agg(to_jsonb(x) ORDER BY x.key) FROM app_settings x));

  WHEN 'settings.save' THEN
    IF NOT EXISTS (SELECT 1 FROM app_settings WHERE key = p->>'key') THEN RAISE EXCEPTION 'Pengaturan tidak dikenal'; END IF;
    IF p->>'key' = 'app_version' THEN RAISE EXCEPTION 'Versi diatur otomatis oleh db/auth.sql'; END IF;
    IF p->>'key' IN ('session_hours', 'otp_minutes', 'otp_max_attempts', 'login_max_fail', 'lock_minutes')
       AND coalesce(p->>'value', '') !~ '^[1-9][0-9]{0,3}$' THEN
      RAISE EXCEPTION 'Nilai harus angka bulat positif';
    END IF;
    UPDATE app_settings SET value = p->>'value' WHERE key = p->>'key';
    PERFORM _tp_audit(v_uid, v_uname, 'settings.save', 'setting:' || (p->>'key'), p, p_ip);
    v_res := '{}';

  -- ===== Audit =====
  WHEN 'audit.list' THEN
    v_res := jsonb_build_object('items', (SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY x.at DESC), '[]')
      FROM (SELECT a.id, a.at, a.username, a.action, a.target, a.detail, a.ip
            FROM audit_log a LEFT JOIN users u ON u.id = a.user_id
            WHERE (v_all OR u.workspace_id = v_ws)
              AND (coalesce(p->>'q', '') = '' OR a.action ILIKE '%' || (p->>'q') || '%'
                   OR a.username ILIKE '%' || (p->>'q') || '%' OR a.target ILIKE '%' || (p->>'q') || '%')
            ORDER BY a.at DESC LIMIT v_limit) x));
  END CASE;

  RETURN jsonb_build_object('ok', true) || coalesce(v_res, '{}'::jsonb);

EXCEPTION
  WHEN unique_violation THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Data sudah ada (duplikat)');
  WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_con = CONSTRAINT_NAME;
    RETURN jsonb_build_object('ok', false, 'error', CASE v_con
      WHEN 'users_username_check'  THEN 'Username 3–40 karakter: huruf kecil, angka, titik, garis bawah, strip'
      WHEN 'users_email_check'     THEN 'Format email tidak valid'
      WHEN 'users_otp_email_check' THEN 'Format email OTP tidak valid'
      WHEN 'roles_code_check'      THEN 'Kode peran 2–30 karakter: huruf kecil, angka, garis bawah'
      WHEN 'watchlist_term_check'  THEN 'Term tidak valid'
      WHEN 'watchlist_term_type_check' THEN 'Tipe harus keyword atau hashtag'
      WHEN 'platforms_collector_check' THEN 'Collector harus api atau ingest'
      ELSE 'Format data tidak valid (' || coalesce(v_con, '') || ')' END);
  WHEN foreign_key_violation THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Referensi tidak valid (platform/workspace/peran tidak ada)');
  WHEN not_null_violation THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Ada kolom wajib yang kosong');
  WHEN invalid_text_representation OR invalid_parameter_value OR numeric_value_out_of_range THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Format input tidak valid');
  WHEN raise_exception THEN
    RETURN jsonb_build_object('ok', false, 'error', SQLERRM);
END;
$$;
