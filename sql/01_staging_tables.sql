-- 01_staging_tables.sql
-- One raw table per CSV file. Every column is TEXT and holds the value exactly as it was in the file.
-- raw_id is the row number in the file (1 = first data row), so every original row stays traceable.
-- The column order matches the CSV header; src/pipeline.py checks this before loading.

-- ---------- Source A: sports-reference (Kaggle, heesoo37) ----------

CREATE TABLE stg_a_athlete_events (
    raw_id INTEGER PRIMARY KEY,
    id TEXT, name TEXT, sex TEXT, age TEXT, height TEXT, weight TEXT,
    team TEXT, noc TEXT, games TEXT, year TEXT, season TEXT, city TEXT,
    sport TEXT, event TEXT, medal TEXT
);

CREATE TABLE stg_a_noc_regions (
    raw_id INTEGER PRIMARY KEY,
    noc TEXT, region TEXT, notes TEXT
);

-- ---------- Source B: Olympedia (Kaggle, josephcheng123456) ----------

CREATE TABLE stg_b_athlete_bio (
    raw_id INTEGER PRIMARY KEY,
    athlete_id TEXT, name TEXT, sex TEXT, born TEXT, height TEXT, weight TEXT,
    country TEXT, country_noc TEXT, description TEXT, special_notes TEXT
);

CREATE TABLE stg_b_event_results (
    raw_id INTEGER PRIMARY KEY,
    edition TEXT, edition_id TEXT, country_noc TEXT, sport TEXT, event TEXT,
    result_id TEXT, athlete TEXT, athlete_id TEXT, pos TEXT, medal TEXT, is_team_sport TEXT
);

CREATE TABLE stg_b_games (
    raw_id INTEGER PRIMARY KEY,
    edition TEXT, edition_id TEXT, edition_url TEXT, year TEXT, city TEXT,
    country_flag_url TEXT, country_noc TEXT, start_date TEXT, end_date TEXT,
    competition_date TEXT, is_held TEXT
);

CREATE TABLE stg_b_country (
    raw_id INTEGER PRIMARY KEY,
    noc TEXT, country TEXT
);

-- official medal tally per country and Games; used only to check our deduplicated medal table
CREATE TABLE stg_b_medal_tally (
    raw_id INTEGER PRIMARY KEY,
    edition TEXT, edition_id TEXT, year TEXT, country TEXT, country_noc TEXT,
    gold TEXT, silver TEXT, bronze TEXT, total TEXT
);

-- ---------- load log (filled by src/pipeline.py) ----------

CREATE TABLE stg_load_log (
    table_name TEXT PRIMARY KEY,
    file_name TEXT NOT NULL,
    csv_records INTEGER NOT NULL,     -- records read by the csv module
    physical_lines INTEGER NOT NULL,  -- line breaks in the file, without the header
    loaded_rows INTEGER NOT NULL,
    loaded_at TEXT DEFAULT CURRENT_TIMESTAMP
);

-- ---------- audit tables: every cleaning step is recorded ----------

-- one row per cleaning step; rows_affected comes from changes() right after the UPDATE / DELETE
CREATE TABLE stg_dq_log (
    log_id INTEGER PRIMARY KEY,
    step TEXT NOT NULL,
    lecture_concept TEXT NOT NULL,
    description TEXT,
    rows_affected INTEGER,
    logged_at TEXT DEFAULT CURRENT_TIMESTAMP
);

-- removed rows are recorded here first, never deleted silently
CREATE TABLE stg_dq_removed_rows (
    source TEXT NOT NULL,       -- staging table the row came from
    raw_id INTEGER NOT NULL,
    reason TEXT NOT NULL,
    PRIMARY KEY (source, raw_id)
);

-- every update-based repair is recorded with the old and the new value
CREATE TABLE stg_dq_changed_values (
    change_id INTEGER PRIMARY KEY,
    source TEXT NOT NULL,
    raw_id INTEGER NOT NULL,
    column_name TEXT NOT NULL,
    old_value TEXT,
    new_value TEXT,
    repair_type TEXT NOT NULL,
    reason TEXT
);
