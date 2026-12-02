-- =====================================================================
-- TrendPilot — data awal (contoh). Sesuaikan sebelum dijalankan.
--   psql "$DATABASE_URL" -f db/seed.sql
-- =====================================================================
SET search_path TO trendpilot, public;

-- ID akun Instagram Professional (Business/Creator) yang terhubung ke Facebook Page.
-- Didapat dari: GET /me/accounts?fields=instagram_business_account
UPDATE platforms
SET config = config || '{"ig_user_id": "ISI_IG_USER_ID", "graph_version": "v24.0"}'::jsonb
WHERE code = 'instagram';

UPDATE platforms
SET config = config || '{"region": "ID"}'::jsonb
WHERE code = 'youtube';

-- Watchlist global (workspace_id NULL = milik DikodeWorks)
-- YouTube: keyword (1 keyword = ±101 unit kuota per run; kuota harian 10.000)
INSERT INTO watchlist (platform, term, term_type) VALUES
  ('youtube', 'kuliner viral',   'keyword'),
  ('youtube', 'review skincare', 'keyword'),
  ('youtube', 'resep mudah',     'keyword'),
  ('youtube', 'tips umkm',       'keyword'),
  ('youtube', 'ootd hijab',      'keyword')
ON CONFLICT DO NOTHING;

-- Instagram: HANYA hashtag (maks 30 hashtag unik per 7 hari per akun IG)
INSERT INTO watchlist (platform, term, term_type) VALUES
  ('instagram', 'kulinerjakarta',    'hashtag'),
  ('instagram', 'skincareindonesia', 'hashtag'),
  ('instagram', 'umkmindonesia',     'hashtag'),
  ('instagram', 'ootdhijab',         'hashtag')
ON CONFLICT DO NOTHING;

-- Threads: keyword (maks 500 query per 7 hari per akun)
INSERT INTO watchlist (platform, term, term_type) VALUES
  ('threads', 'umkm',      'keyword'),
  ('threads', 'skincare',  'keyword'),
  ('threads', 'kuliner',   'keyword')
ON CONFLICT DO NOTHING;
