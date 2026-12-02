-- =====================================================================
-- TrendPilot v1.2 — schema Postgres (Milestone 1: Collect + Analyze)
-- Jalankan sekali:  psql "$DATABASE_URL" -f db/schema.sql
-- Aman dijalankan ulang (idempotent).
-- Butuh PostgreSQL 13+ (gen_random_uuid bawaan).
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS trendpilot;
SET search_path TO trendpilot, public;

-- ---------------------------------------------------------------------
-- Platform: dikelola HANYA oleh DikodeWorks (pelanggan tidak bisa menambah)
--   collector = 'api'    -> ditarik otomatis oleh workflow TP-Collect-*
--   collector = 'ingest' -> data masuk lewat webhook TP-Ingest (Apify/ekspor/manual)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS platforms (
  code        text PRIMARY KEY,
  name        text NOT NULL,
  enabled     boolean NOT NULL DEFAULT true,
  collector   text NOT NULL DEFAULT 'api' CHECK (collector IN ('api','ingest')),
  config      jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at  timestamptz NOT NULL DEFAULT now()
);

INSERT INTO platforms (code, name, collector) VALUES
  ('youtube',   'YouTube',   'api'),
  ('instagram', 'Instagram', 'api'),
  ('threads',   'Threads',   'api'),
  ('tiktok',    'TikTok',    'ingest'),
  ('x',         'X',         'ingest'),
  ('facebook',  'Facebook',  'ingest')
ON CONFLICT (code) DO NOTHING;

-- ---------------------------------------------------------------------
-- Workspace = pelanggan TrendPilot
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS workspaces (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name        text NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- Watchlist: keyword / hashtag yang dipantau per platform
--   workspace_id NULL = daftar global milik DikodeWorks
--   term disimpan huruf kecil, tanpa '#'
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS watchlist (
  id                 bigserial PRIMARY KEY,
  workspace_id       uuid REFERENCES workspaces(id) ON DELETE CASCADE,
  platform           text NOT NULL REFERENCES platforms(code),
  term               text NOT NULL CHECK (term = lower(term) AND term NOT LIKE '#%'),
  term_type          text NOT NULL DEFAULT 'keyword' CHECK (term_type IN ('keyword','hashtag')),
  region             text NOT NULL DEFAULT 'ID',
  active             boolean NOT NULL DEFAULT true,
  meta               jsonb NOT NULL DEFAULT '{}'::jsonb,
  last_collected_at  timestamptz,
  created_at         timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS watchlist_uniq
  ON watchlist (coalesce(workspace_id, '00000000-0000-0000-0000-000000000000'::uuid), platform, term_type, term);

-- ---------------------------------------------------------------------
-- Konten yang terkumpul (1 baris per post/video per platform)
-- engagement = likes + 2*comments + 3*shares + 0.01*views
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS content_items (
  id             bigserial PRIMARY KEY,
  platform       text NOT NULL REFERENCES platforms(code),
  external_id    text NOT NULL,
  url            text,
  author         text,
  title          text,
  body           text,
  hashtags       text[] NOT NULL DEFAULT '{}',
  matched_terms  text[] NOT NULL DEFAULT '{}',
  sources        text[] NOT NULL DEFAULT '{}',
  media_type     text,
  published_at   timestamptz,
  views          bigint,
  likes          bigint,
  comments       bigint,
  shares         bigint,
  engagement     numeric GENERATED ALWAYS AS (
                   coalesce(likes,0) + 2*coalesce(comments,0) + 3*coalesce(shares,0) + 0.01*coalesce(views,0)
                 ) STORED,
  first_seen_at  timestamptz NOT NULL DEFAULT now(),
  last_seen_at   timestamptz NOT NULL DEFAULT now(),
  raw            jsonb,
  UNIQUE (platform, external_id)
);
CREATE INDEX IF NOT EXISTS content_items_hashtags_gin ON content_items USING gin (hashtags);
CREATE INDEX IF NOT EXISTS content_items_pub   ON content_items (platform, published_at DESC);
CREATE INDEX IF NOT EXISTS content_items_seen  ON content_items (platform, last_seen_at DESC);

-- Riwayat metrik tiap kali item terlihat -> dipakai menghitung velocity
CREATE TABLE IF NOT EXISTS metric_snapshots (
  item_id      bigint NOT NULL REFERENCES content_items(id) ON DELETE CASCADE,
  captured_at  timestamptz NOT NULL DEFAULT now(),
  views        bigint,
  likes        bigint,
  comments     bigint,
  shares       bigint,
  engagement   numeric,
  PRIMARY KEY (item_id, captured_at)
);
CREATE INDEX IF NOT EXISTS metric_snapshots_time ON metric_snapshots (captured_at);

-- Log setiap pemanggilan ingest
CREATE TABLE IF NOT EXISTS collect_runs (
  id         bigserial PRIMARY KEY,
  platform   text NOT NULL,
  source     text,
  items_in   int NOT NULL DEFAULT 0,
  items_new  int NOT NULL DEFAULT 0,
  ran_at     timestamptz NOT NULL DEFAULT now()
);

-- Hasil analisis tren (1 batch per computed_at)
CREATE TABLE IF NOT EXISTS trend_scores (
  id              bigserial PRIMARY KEY,
  computed_at     timestamptz NOT NULL,
  platform        text NOT NULL,
  term            text NOT NULL,
  posts_24h       int NOT NULL,
  posts_prev_24h  int NOT NULL,
  growth          numeric NOT NULL,
  engagement_24h  numeric NOT NULL,
  velocity_24h    numeric NOT NULL,
  score           numeric NOT NULL,
  rank            int NOT NULL,
  sample_urls     text[] NOT NULL DEFAULT '{}'
);
CREATE INDEX IF NOT EXISTS trend_scores_latest ON trend_scores (platform, computed_at DESC, rank);

-- =====================================================================
-- tp_ingest(platform, source, rows jsonb)
-- Dipanggil oleh SEMUA collector. rows = array objek:
--   { external_id*, url, author, title, body, hashtags[], matched_term,
--     media_type, published_at, views, likes, comments, shares, raw }
-- Upsert ke content_items + simpan snapshot metrik + log run.
-- =====================================================================
CREATE OR REPLACE FUNCTION tp_ingest(p_platform text, p_source text, p_rows jsonb)
RETURNS TABLE (items_in int, items_new int)
LANGUAGE plpgsql
SET search_path = trendpilot, public
AS $$
#variable_conflict use_column
DECLARE
  v_in  int := 0;
  v_new int := 0;
  v_rows jsonb := CASE WHEN jsonb_typeof(p_rows) = 'array' THEN p_rows ELSE '[]'::jsonb END;
BEGIN
  WITH r AS (
    SELECT *
    FROM jsonb_to_recordset(v_rows) AS x(
      external_id text, url text, author text, title text, body text,
      hashtags text[], matched_term text, media_type text, published_at timestamptz,
      views bigint, likes bigint, comments bigint, shares bigint, raw jsonb)
    WHERE x.external_id IS NOT NULL AND x.external_id <> ''
  ),
  base AS (
    SELECT DISTINCT ON (external_id) *
    FROM r
    ORDER BY external_id, views DESC NULLS LAST
  ),
  terms AS (
    SELECT external_id,
           array_remove(array_agg(DISTINCT lower(matched_term)), NULL) AS mt
    FROM r GROUP BY external_id
  ),
  up AS (
    INSERT INTO content_items AS c
      (platform, external_id, url, author, title, body, hashtags, matched_terms, sources,
       media_type, published_at, views, likes, comments, shares, raw)
    SELECT p_platform, b.external_id, b.url, b.author, b.title, b.body,
           coalesce((SELECT array_agg(DISTINCT lower(trim(leading '#' from h)))
                     FROM unnest(b.hashtags) h
                     WHERE h IS NOT NULL AND trim(leading '#' from h) <> ''), '{}'),
           coalesce(t.mt, '{}'),
           ARRAY[coalesce(p_source, 'unknown')],
           b.media_type, b.published_at, b.views, b.likes, b.comments, b.shares, b.raw
    FROM base b JOIN terms t USING (external_id)
    ON CONFLICT (platform, external_id) DO UPDATE SET
      url           = coalesce(EXCLUDED.url, c.url),
      author        = coalesce(EXCLUDED.author, c.author),
      title         = coalesce(EXCLUDED.title, c.title),
      body          = coalesce(EXCLUDED.body, c.body),
      hashtags      = CASE WHEN cardinality(EXCLUDED.hashtags) > 0 THEN EXCLUDED.hashtags ELSE c.hashtags END,
      matched_terms = ARRAY(SELECT DISTINCT x FROM unnest(c.matched_terms || EXCLUDED.matched_terms) x ORDER BY x),
      sources       = ARRAY(SELECT DISTINCT x FROM unnest(c.sources || EXCLUDED.sources) x ORDER BY x),
      media_type    = coalesce(EXCLUDED.media_type, c.media_type),
      published_at  = coalesce(EXCLUDED.published_at, c.published_at),
      views         = coalesce(EXCLUDED.views, c.views),
      likes         = coalesce(EXCLUDED.likes, c.likes),
      comments      = coalesce(EXCLUDED.comments, c.comments),
      shares        = coalesce(EXCLUDED.shares, c.shares),
      raw           = coalesce(EXCLUDED.raw, c.raw),
      last_seen_at  = now()
    RETURNING c.id, (xmax = 0) AS inserted, c.views, c.likes, c.comments, c.shares, c.engagement
  ),
  snap AS (
    INSERT INTO metric_snapshots (item_id, captured_at, views, likes, comments, shares, engagement)
    SELECT id, now(), views, likes, comments, shares, engagement FROM up
    ON CONFLICT DO NOTHING
    RETURNING 1
  )
  SELECT count(*)::int, (count(*) FILTER (WHERE inserted))::int
    INTO v_in, v_new
  FROM up;

  INSERT INTO collect_runs (platform, source, items_in, items_new)
  VALUES (p_platform, p_source, v_in, v_new);

  UPDATE watchlist w SET last_collected_at = now()
  WHERE w.platform = p_platform
    AND w.term IN (SELECT lower(trim(leading '#' from x.matched_term))
                   FROM jsonb_to_recordset(v_rows) AS x(matched_term text)
                   WHERE x.matched_term IS NOT NULL);

  RETURN QUERY SELECT v_in, v_new;
END;
$$;

-- =====================================================================
-- tp_compute_trends(window, top_n)
-- Skor tren per (platform, hashtag):
--   posts_24h      = jumlah post terbit dalam window
--   posts_prev_24h = jumlah post terbit di window sebelumnya
--   growth         = (posts_24h - posts_prev) / max(posts_prev,1), dibatasi -1..5
--   engagement_24h = total engagement item yang terlihat dalam window
--   velocity_24h   = kenaikan engagement (snapshot) dalam window
--   score          = 0.35 ln(1+eng) + 0.35 ln(1+velocity) + 0.20 ln(1+posts) + 0.10 growth
-- =====================================================================
CREATE OR REPLACE FUNCTION tp_compute_trends(p_window interval DEFAULT '24 hours', p_top int DEFAULT 50)
RETURNS TABLE (platform text, terms int, computed_at timestamptz)
LANGUAGE plpgsql
SET search_path = trendpilot, public
AS $$
#variable_conflict use_column
DECLARE
  v_now timestamptz := now();
BEGIN
  INSERT INTO trend_scores
    (computed_at, platform, term, posts_24h, posts_prev_24h, growth,
     engagement_24h, velocity_24h, score, rank, sample_urls)
  WITH tags AS (
    SELECT ci.id, ci.platform, ci.url, ci.engagement, ci.published_at, ci.last_seen_at, h AS term
    FROM content_items ci
    CROSS JOIN LATERAL unnest(ci.hashtags) h
    WHERE ci.last_seen_at >= v_now - p_window
       OR ci.published_at >= v_now - 2 * p_window
  ),
  vel AS (
    SELECT s.item_id, max(s.engagement) - min(s.engagement) AS v
    FROM metric_snapshots s
    WHERE s.captured_at >= v_now - p_window
    GROUP BY s.item_id
  ),
  agg AS (
    SELECT t.platform, t.term,
      count(*) FILTER (WHERE t.published_at >= v_now - p_window)                                  AS posts_now,
      count(*) FILTER (WHERE t.published_at <  v_now - p_window AND t.published_at >= v_now - 2*p_window) AS posts_prev,
      coalesce(sum(t.engagement) FILTER (WHERE t.last_seen_at >= v_now - p_window), 0)            AS eng_now,
      coalesce(sum(vel.v), 0)                                                                     AS velocity,
      (array_agg(t.url ORDER BY t.engagement DESC NULLS LAST) FILTER (WHERE t.url IS NOT NULL))[1:3] AS samples
    FROM tags t
    LEFT JOIN vel ON vel.item_id = t.id
    GROUP BY t.platform, t.term
  ),
  scored AS (
    SELECT a.*,
      round(least(greatest((a.posts_now - a.posts_prev)::numeric / greatest(a.posts_prev, 1), -1), 5), 4) AS growth
    FROM agg a
    WHERE a.posts_now > 0 OR a.eng_now > 0 OR a.velocity > 0
  ),
  ranked AS (
    SELECT s.*,
      round(0.35 * ln(1 + s.eng_now::numeric)
          + 0.35 * ln(1 + s.velocity::numeric)
          + 0.20 * ln(1 + s.posts_now::numeric)
          + 0.10 * s.growth, 4) AS score
    FROM scored s
  ),
  final AS (
    SELECT r.*, row_number() OVER (PARTITION BY r.platform ORDER BY r.score DESC, r.posts_now DESC, r.term) AS rk
    FROM ranked r
  )
  SELECT v_now, f.platform, f.term, f.posts_now, f.posts_prev, f.growth,
         f.eng_now, f.velocity, f.score, f.rk, coalesce(f.samples, '{}')
  FROM final f
  WHERE f.rk <= p_top;

  RETURN QUERY
    SELECT ts.platform, count(*)::int, v_now
    FROM trend_scores ts
    WHERE ts.computed_at = v_now
    GROUP BY ts.platform
    ORDER BY ts.platform;
END;
$$;

-- Tren terbaru per platform (dipakai dashboard / TP-API-Trends)
CREATE OR REPLACE VIEW v_trends_latest AS
SELECT ts.*
FROM trend_scores ts
JOIN (SELECT platform, max(computed_at) AS mc FROM trend_scores GROUP BY platform) l
  ON l.platform = ts.platform AND l.mc = ts.computed_at;

-- Pembersihan berkala: snapshot > 30 hari, skor > 90 hari, log > 90 hari
CREATE OR REPLACE FUNCTION tp_cleanup()
RETURNS TABLE (snapshots_deleted int, scores_deleted int, runs_deleted int)
LANGUAGE plpgsql
SET search_path = trendpilot, public
AS $$
DECLARE a int; b int; c int;
BEGIN
  DELETE FROM metric_snapshots WHERE captured_at < now() - interval '30 days'; GET DIAGNOSTICS a = ROW_COUNT;
  DELETE FROM trend_scores     WHERE computed_at < now() - interval '90 days'; GET DIAGNOSTICS b = ROW_COUNT;
  DELETE FROM collect_runs     WHERE ran_at      < now() - interval '90 days'; GET DIAGNOSTICS c = ROW_COUNT;
  RETURN QUERY SELECT a, b, c;
END;
$$;
