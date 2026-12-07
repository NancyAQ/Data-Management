-- 01_staging_indexes.sql
-- Runs right after the raw CSV files are loaded (indexes are built once after the load,
-- which is cheaper than updating them on every insert).
-- Without these, every anti-join (NOT EXISTS) in the profiling and cleaning files scans the
-- other table once per row: the inclusion-dependency checks took minutes instead of seconds.
-- The raw tables themselves are never changed after loading.

CREATE INDEX idx_stg_a_events_id     ON stg_a_athlete_events (id);
CREATE INDEX idx_stg_a_events_noc    ON stg_a_athlete_events (noc);
CREATE INDEX idx_stg_a_noc_noc       ON stg_a_noc_regions (noc);
CREATE INDEX idx_stg_b_bio_id        ON stg_b_athlete_bio (athlete_id);
CREATE INDEX idx_stg_b_results_ath   ON stg_b_event_results (athlete_id);
CREATE INDEX idx_stg_b_results_noc   ON stg_b_event_results (country_noc);
CREATE INDEX idx_stg_b_results_ed    ON stg_b_event_results (edition);
CREATE INDEX idx_stg_b_country_noc   ON stg_b_country (noc);
CREATE INDEX idx_stg_b_games_edition ON stg_b_games (edition);
