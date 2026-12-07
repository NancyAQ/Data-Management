-- 04_clean.sql
-- Typed, cleaned copies of the raw staging tables. The raw tables stay unchanged, so every original
-- value can still be found through raw_id.
-- Pattern used for every step:
--   1. (repairs only) record the old and new value in stg_dq_changed_values / stg_dq_removed_rows
--   2. UPDATE / DELETE
--   3. log the step with changes() (= rows affected by the previous statement) in stg_dq_log
-- Mass formatting steps (trim, 'NA' -> NULL) are only counted in stg_dq_log: the old value is the raw value.
-- Columns are declared with a type, so SQLite's type affinity turns the text '24' into the integer 24 when it is
-- copied in. Values that are not numbers (e.g. 'NA', '80-82') stay text until a step below fixes them, and a
-- typeof() check at the end proves every value was converted (SQLite does not fail on a bad CAST).

-- =====================================================================
-- Source A: athlete_events
-- =====================================================================

CREATE TABLE stg_a_clean (
    raw_id INTEGER PRIMARY KEY,
    athlete_id INTEGER NOT NULL,
    name TEXT NOT NULL,
    sex TEXT NOT NULL,
    age INTEGER,
    height REAL,
    weight REAL,
    team TEXT NOT NULL,
    team_clean TEXT,          -- team without the "-1", "-2" suffix
    noc TEXT NOT NULL,
    games TEXT NOT NULL,      -- 'YYYY Summer' / 'YYYY Winter'
    year INTEGER NOT NULL,
    season TEXT NOT NULL,
    city TEXT NOT NULL,
    sport TEXT NOT NULL,
    event TEXT NOT NULL,
    event_gender TEXT,        -- M / W / X (mixed or open)
    event_name TEXT,          -- event without sport and gender, e.g. '100 metres Freestyle'
    medal TEXT
);

INSERT INTO stg_a_clean (raw_id, athlete_id, name, sex, age, height, weight, team, noc, games, year, season,
                         city, sport, event, medal)
SELECT raw_id, id, name, sex, age, height, weight, team, noc, games, year, season, city, sport, event, medal
FROM stg_a_athlete_events;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('A: copy raw rows', 'staging', 'stg_a_athlete_events -> stg_a_clean', changes());

-- ---- missing values: 'NA' -> NULL ----
UPDATE stg_a_clean SET age = NULL WHERE age = 'NA';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('A: Age NA -> NULL', 'missing values', 'NA marks an unknown age; stored as NULL (not dropped)', changes());

UPDATE stg_a_clean SET height = NULL WHERE height = 'NA';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('A: Height NA -> NULL', 'missing values', 'unknown height stored as NULL (not dropped)', changes());

UPDATE stg_a_clean SET weight = NULL WHERE weight = 'NA';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('A: Weight NA -> NULL', 'missing values', 'unknown weight stored as NULL (not dropped)', changes());

-- Medal NA is not unknown data: it means "no medal". Default value from domain knowledge
-- (like "0 inch of snow" in the lecture). NULL in the medal column = no medal.
UPDATE stg_a_clean SET medal = NULL WHERE medal = 'NA';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('A: Medal NA -> NULL (no medal)', 'missing values: default value from domain knowledge',
        'NA in Medal means the athlete did not win a medal', changes());

-- ---- inconsistent representation: whitespace in names ----
UPDATE stg_a_clean
SET name = trim(replace(replace(replace(name, '  ', ' '), '  ', ' '), '  ', ' '))
WHERE name <> trim(replace(replace(replace(name, '  ', ' '), '  ', ' '), '  ', ' '));
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('A: trim names, collapse double spaces', 'inconsistent representation',
        'leading/trailing spaces removed, runs of spaces replaced by one space', changes());

-- ---- team name without the "-1" / "-12" suffix (several boats / pairs of one country) ----
UPDATE stg_a_clean
SET team_clean = CASE
        WHEN team GLOB '*-[0-9][0-9]' THEN substr(team, 1, length(team) - 3)
        WHEN team GLOB '*-[0-9]'      THEN substr(team, 1, length(team) - 2)
        ELSE team END;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'A: team suffix removed (team_clean)', 'inconsistent representation',
       'e.g. "United States-1" -> "United States"; original kept in team', COUNT(*)
FROM stg_a_clean WHERE team_clean <> team;

-- ---- event split into gender and name: 'Swimming Men''s 100 metres Freestyle' -> M, '100 metres Freestyle' ----
UPDATE stg_a_clean
SET event_gender = CASE
        WHEN substr(event, length(sport) + 2) LIKE 'Men''s %'   THEN 'M'
        WHEN substr(event, length(sport) + 2) LIKE 'Women''s %' THEN 'W'
        WHEN substr(event, length(sport) + 2) LIKE 'Mixed %'    THEN 'X' END,
    event_name = substr(substr(event, length(sport) + 2), instr(substr(event, length(sport) + 2), ' ') + 1);

-- ---- exact duplicate rows (Lecture 5: duplicates must be treated with caution) ----
-- Decision from profiling: an identical row repeated (Art Competitions: several works in one event;
-- a few Sailing / Cycling rows) is not a separate participation. Keep the first row, record the others.
INSERT INTO stg_dq_removed_rows (source, raw_id, reason)
SELECT 'stg_a_athlete_events', raw_id, 'exact duplicate of raw_id ' || first_raw_id
FROM (SELECT raw_id,
             ROW_NUMBER() OVER w AS rn,
             FIRST_VALUE(raw_id) OVER w AS first_raw_id
      FROM stg_a_clean
      WINDOW w AS (PARTITION BY athlete_id, name, sex, age, height, weight, team, noc, games, year, season,
                                city, sport, event, medal
                   ORDER BY raw_id))
WHERE rn > 1;

DELETE FROM stg_a_clean
WHERE raw_id IN (SELECT raw_id FROM stg_dq_removed_rows WHERE source = 'stg_a_athlete_events');
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('A: exact duplicate rows deleted', 'duplicates: deletion-based',
        'all columns equal except raw_id; first row kept, others in stg_dq_removed_rows', changes());

-- =====================================================================
-- Source B: athlete bio
-- =====================================================================

CREATE TABLE stg_b_bio_clean (
    athlete_id INTEGER PRIMARY KEY,
    raw_id INTEGER NOT NULL UNIQUE,
    name TEXT NOT NULL,
    sex TEXT NOT NULL,
    born_raw TEXT,
    birth_date TEXT,           -- 'YYYY-MM-DD' when the full date is known
    birth_year INTEGER,
    birth_precision TEXT,      -- day / month / year / circa / one of two years / NULL
    height REAL,
    weight REAL,
    country TEXT,
    noc TEXT NOT NULL
);

INSERT INTO stg_b_bio_clean (athlete_id, raw_id, name, sex, born_raw, height, weight, country, noc)
SELECT athlete_id, raw_id, name, sex, born, height, weight, country, country_noc
FROM stg_b_athlete_bio;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: copy raw rows', 'staging', 'stg_b_athlete_bio -> stg_b_bio_clean', changes());

-- ---- inconsistent representation ----
UPDATE stg_b_bio_clean SET sex = CASE sex WHEN 'Male' THEN 'M' WHEN 'Female' THEN 'F' END;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: sex Male/Female -> M/F', 'inconsistent representation', 'same coding as Source A', changes());

UPDATE stg_b_bio_clean SET country = trim(country) WHERE country <> trim(country);
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: trim country', 'inconsistent representation', 'every country value started with a space', changes());

UPDATE stg_b_bio_clean
SET name = trim(replace(replace(replace(name, '  ', ' '), '  ', ' '), '  ', ' '))
WHERE name <> trim(replace(replace(replace(name, '  ', ' '), '  ', ' '), '  ', ' '));
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: trim names, collapse double spaces', 'inconsistent representation',
        'mostly athletes known by one name, stored with a leading space', changes());

-- ---- missing values: empty -> NULL ----
UPDATE stg_b_bio_clean SET height = NULL WHERE height = '';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: Height empty -> NULL', 'missing values', 'unknown height stored as NULL (not dropped)', changes());

UPDATE stg_b_bio_clean SET weight = NULL WHERE weight = '';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: Weight empty -> NULL', 'missing values', 'unknown weight stored as NULL (not dropped)', changes());

-- ---- pattern violations in Weight: update-based repair, every change recorded ----
-- 'a-b' (a range, e.g. '80-82') and 'a, b' (two values, e.g. '58, 68') -> the midpoint (a + b) / 2.
-- The true weight lies between the two values, so the midpoint is off by at most half the width;
-- for 90 % of the ranges the width is 10 kg or less (see docs/findings.md).
INSERT INTO stg_dq_changed_values (source, raw_id, column_name, old_value, new_value, repair_type, reason)
SELECT 'stg_b_athlete_bio', raw_id, 'weight', weight,
       (CAST(substr(weight, 1, instr(weight, '-') - 1) AS REAL) + CAST(substr(weight, instr(weight, '-') + 1) AS REAL)) / 2,
       'update-based', 'weight given as a range: midpoint'
FROM stg_b_bio_clean WHERE typeof(weight) = 'text' AND weight GLOB '[0-9]*-[0-9]*';

UPDATE stg_b_bio_clean
SET weight = (CAST(substr(weight, 1, instr(weight, '-') - 1) AS REAL) + CAST(substr(weight, instr(weight, '-') + 1) AS REAL)) / 2
WHERE typeof(weight) = 'text' AND weight GLOB '[0-9]*-[0-9]*';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: weight range -> midpoint', 'pattern violation: update-based repair', 'e.g. 80-82 -> 81', changes());

INSERT INTO stg_dq_changed_values (source, raw_id, column_name, old_value, new_value, repair_type, reason)
SELECT 'stg_b_athlete_bio', raw_id, 'weight', weight,
       (CAST(substr(weight, 1, instr(weight, ',') - 1) AS REAL) + CAST(substr(weight, instr(weight, ',') + 1) AS REAL)) / 2,
       'update-based', 'two weights listed: midpoint'
FROM stg_b_bio_clean WHERE typeof(weight) = 'text' AND weight GLOB '[0-9]*, [0-9]*';

UPDATE stg_b_bio_clean
SET weight = (CAST(substr(weight, 1, instr(weight, ',') - 1) AS REAL) + CAST(substr(weight, instr(weight, ',') + 1) AS REAL)) / 2
WHERE typeof(weight) = 'text' AND weight GLOB '[0-9]*, [0-9]*';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: two weights -> midpoint', 'pattern violation: update-based repair', 'e.g. "58, 68" -> 63', changes());

-- decimal comma ('77,5') -> 77.5
INSERT INTO stg_dq_changed_values (source, raw_id, column_name, old_value, new_value, repair_type, reason)
SELECT 'stg_b_athlete_bio', raw_id, 'weight', weight, CAST(replace(weight, ',', '.') AS REAL),
       'update-based', 'decimal comma'
FROM stg_b_bio_clean WHERE typeof(weight) = 'text' AND weight GLOB '[0-9]*,[0-9]*';

UPDATE stg_b_bio_clean SET weight = CAST(replace(weight, ',', '.') AS REAL)
WHERE typeof(weight) = 'text' AND weight GLOB '[0-9]*,[0-9]*';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: decimal comma in weight', 'inconsistent representation: update-based repair', '77,5 -> 77.5', changes());

-- numbers with an invisible character around them: keep only the digits
INSERT INTO stg_dq_changed_values (source, raw_id, column_name, old_value, new_value, repair_type, reason)
SELECT 'stg_b_athlete_bio', raw_id, 'weight', weight,
       CAST(trim(weight, ' ' || char(160) || char(9) || char(8203) || char(65279)) AS REAL),
       'update-based', 'invisible character around the number'
FROM stg_b_bio_clean
WHERE typeof(weight) = 'text' AND trim(weight, ' ' || char(160) || char(9) || char(8203) || char(65279)) GLOB '[0-9]*'
  AND NOT trim(weight, ' ' || char(160) || char(9) || char(8203) || char(65279)) GLOB '*[^0-9.]*';

UPDATE stg_b_bio_clean SET weight = CAST(trim(weight, ' ' || char(160) || char(9) || char(8203) || char(65279)) AS REAL)
WHERE typeof(weight) = 'text' AND trim(weight, ' ' || char(160) || char(9) || char(8203) || char(65279)) GLOB '[0-9]*'
  AND NOT trim(weight, ' ' || char(160) || char(9) || char(8203) || char(65279)) GLOB '*[^0-9.]*';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: invisible character in weight', 'typo / pattern violation: update-based repair', NULL, changes());

-- anything still not a number cannot be repaired: NULL, and recorded
INSERT INTO stg_dq_changed_values (source, raw_id, column_name, old_value, new_value, repair_type, reason)
SELECT 'stg_b_athlete_bio', raw_id, 'weight', weight, NULL, 'set to NULL', 'not a number, no clear repair'
FROM stg_b_bio_clean WHERE typeof(weight) = 'text';
UPDATE stg_b_bio_clean SET weight = NULL WHERE typeof(weight) = 'text';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: unrepairable weight -> NULL', 'pattern violation', NULL, changes());

-- ---- birth dates: free text -> year (and full date where possible) ----
-- 'd Month yyyy'  e.g. '4 April 1949'
UPDATE stg_b_bio_clean
SET birth_year = CAST(substr(born_raw, -4) AS INTEGER),
    birth_date = printf('%04d-%02d-%02d', CAST(substr(born_raw, -4) AS INTEGER),
                        (SELECT num FROM stg_month m
                         WHERE m.name = substr(born_raw, instr(born_raw, ' ') + 1, length(born_raw) - instr(born_raw, ' ') - 5)),
                        CAST(substr(born_raw, 1, instr(born_raw, ' ') - 1) AS INTEGER)),
    birth_precision = 'day'
WHERE born_raw GLOB '[0-9]* [A-Z]* [0-9][0-9][0-9][0-9]'
  AND substr(born_raw, instr(born_raw, ' ') + 1, length(born_raw) - instr(born_raw, ' ') - 5) IN (SELECT name FROM stg_month);
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: born "d Month yyyy" parsed', 'inconsistent representation', 'full birth date', changes());

-- 'Month yyyy'
UPDATE stg_b_bio_clean
SET birth_year = CAST(substr(born_raw, -4) AS INTEGER), birth_precision = 'month'
WHERE birth_year IS NULL AND born_raw GLOB '[A-Z]* [0-9][0-9][0-9][0-9]'
  AND substr(born_raw, 1, length(born_raw) - 5) IN (SELECT name FROM stg_month);
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: born "Month yyyy" parsed', 'inconsistent representation', 'year only', changes());

-- 'yyyy'
UPDATE stg_b_bio_clean SET birth_year = CAST(born_raw AS INTEGER), birth_precision = 'year'
WHERE birth_year IS NULL AND born_raw GLOB '[0-9][0-9][0-9][0-9]';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: born "yyyy" parsed', 'inconsistent representation', NULL, changes());

-- '(circa yyyy)'
UPDATE stg_b_bio_clean SET birth_year = CAST(substr(born_raw, 8, 4) AS INTEGER), birth_precision = 'circa'
WHERE birth_year IS NULL AND born_raw GLOB '(circa [0-9][0-9][0-9][0-9])';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: born "(circa yyyy)" parsed', 'inconsistent representation', 'approximate year', changes());

-- '(yyyy or yyyy)': the first year is kept, precision says it may be the next one
UPDATE stg_b_bio_clean SET birth_year = CAST(substr(born_raw, 2, 4) AS INTEGER), birth_precision = 'one of two years'
WHERE birth_year IS NULL AND born_raw GLOB '([0-9][0-9][0-9][0-9] or [0-9][0-9][0-9][0-9])';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B bio: born "(yyyy or yyyy)" parsed', 'inconsistent representation', 'first of the two years', changes());

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'B bio: born not parsed (place or other text)', 'pattern violation',
       'born holds e.g. a birth place; birth_year stays NULL', COUNT(*)
FROM stg_b_bio_clean WHERE birth_year IS NULL AND born_raw <> '';

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'B bio: born empty', 'missing values', 'birth_year stays NULL', COUNT(*)
FROM stg_b_bio_clean WHERE born_raw = '';

UPDATE stg_b_bio_clean SET born_raw = NULL WHERE born_raw = '';

-- =====================================================================
-- Source B: event results
-- =====================================================================

CREATE TABLE stg_b_results_clean (
    raw_id INTEGER PRIMARY KEY,
    edition TEXT NOT NULL,
    edition_kind TEXT NOT NULL,   -- Summer / Winter / Intercalated / Equestrian
    games TEXT NOT NULL,          -- same format as Source A: 'YYYY Summer'
    year INTEGER NOT NULL,
    season TEXT NOT NULL,
    noc TEXT NOT NULL,
    sport TEXT NOT NULL,
    event TEXT NOT NULL,
    event_gender TEXT,            -- M / W / X
    event_name TEXT,              -- event without the gender, e.g. '100 metres Freestyle'
    result_id INTEGER NOT NULL,
    athlete_name TEXT NOT NULL,   -- the name used at that Games (can differ from the bio name)
    athlete_id INTEGER NOT NULL,
    pos TEXT,
    medal TEXT,
    is_team_sport INTEGER NOT NULL CHECK (is_team_sport IN (0, 1))
);

INSERT INTO stg_b_results_clean (raw_id, edition, edition_kind, games, year, season, noc, sport, event, result_id,
                                 athlete_name, athlete_id, pos, medal, is_team_sport)
SELECT raw_id,
       replace(edition, '  ', ' '),
       CASE WHEN edition LIKE '% Summer Olympics' THEN 'Summer'
            WHEN edition LIKE '% Winter Olympics' THEN 'Winter'
            WHEN edition LIKE '% Intercalated Games' THEN 'Intercalated'
            WHEN edition LIKE '% Equestrian Olympics' THEN 'Equestrian' END,
       substr(edition, 1, 4) || ' ' || CASE WHEN edition LIKE '% Winter Olympics' THEN 'Winter' ELSE 'Summer' END,
       CAST(substr(edition, 1, 4) AS INTEGER),
       CASE WHEN edition LIKE '% Winter Olympics' THEN 'Winter' ELSE 'Summer' END,
       country_noc, sport, event, result_id, trim(athlete), athlete_id, pos, medal,
       CASE is_team_sport WHEN 'True' THEN 1 WHEN 'False' THEN 0 END
FROM stg_b_event_results;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B results: copy raw rows', 'staging',
        'edition mapped to Source A games format; 1906 Intercalated and 1956 Equestrian -> Summer of that year', changes());

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'B results: special editions mapped', 'inconsistent representation',
       '1906 Intercalated Games -> 1906 Summer, 1956 Equestrian Olympics -> 1956 Summer (as in Source A)', COUNT(*)
FROM stg_b_results_clean WHERE edition_kind IN ('Intercalated', 'Equestrian');

UPDATE stg_b_results_clean SET medal = NULL WHERE medal = '';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B results: empty medal -> NULL (no medal)', 'missing values: default value from domain knowledge',
        'empty medal means no medal', changes());

UPDATE stg_b_results_clean SET pos = NULL WHERE pos = '';

-- event split: '100 metres Freestyle, Men' -> '100 metres Freestyle', M
UPDATE stg_b_results_clean
SET event_gender = CASE
        WHEN event LIKE '%, Men' OR event LIKE '%, Boys' THEN 'M'
        WHEN event LIKE '%, Women' OR event LIKE '%, Girls' THEN 'W'
        WHEN event LIKE '%, Mixed' OR event LIKE '%, Open' THEN 'X' END,
    event_name = CASE
        WHEN event LIKE '%, Men' THEN substr(event, 1, length(event) - 5)
        WHEN event LIKE '%, Boys' THEN substr(event, 1, length(event) - 6)
        WHEN event LIKE '%, Women' THEN substr(event, 1, length(event) - 7)
        WHEN event LIKE '%, Girls' THEN substr(event, 1, length(event) - 7)
        WHEN event LIKE '%, Mixed' THEN substr(event, 1, length(event) - 7)
        WHEN event LIKE '%, Open' THEN substr(event, 1, length(event) - 6)
        ELSE event END;

-- ---- exact duplicate rows ----
INSERT INTO stg_dq_removed_rows (source, raw_id, reason)
SELECT 'stg_b_event_results', raw_id, 'exact duplicate of raw_id ' || first_raw_id
FROM (SELECT raw_id,
             ROW_NUMBER() OVER w AS rn,
             FIRST_VALUE(raw_id) OVER w AS first_raw_id
      FROM stg_b_results_clean
      WINDOW w AS (PARTITION BY edition, noc, sport, event, result_id, athlete_name, athlete_id, pos, medal,
                                is_team_sport
                   ORDER BY raw_id))
WHERE rn > 1;

DELETE FROM stg_b_results_clean
WHERE raw_id IN (SELECT raw_id FROM stg_dq_removed_rows WHERE source = 'stg_b_event_results');
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B results: exact duplicate rows deleted', 'duplicates: deletion-based',
        'all columns equal except raw_id; first row kept, others in stg_dq_removed_rows', changes());

-- =====================================================================
-- Normalized names for entity resolution (one row per athlete and source)
-- =====================================================================

CREATE TABLE stg_name_norm (
    source TEXT NOT NULL CHECK (source IN ('A', 'B')),
    athlete_key INTEGER NOT NULL,   -- athlete id in that source
    name TEXT NOT NULL,             -- cleaned name
    name_core TEXT,                 -- without nickname "..." and (...) parts
    name_ascii TEXT,                -- unaccent + character map
    name_norm TEXT,                 -- lower case, punctuation -> space, single spaces
    name_a_style TEXT,              -- Source B only: name with non-ASCII letters deleted, the way Source A stores names
    PRIMARY KEY (source, athlete_key)
);

INSERT INTO stg_name_norm (source, athlete_key, name)
SELECT DISTINCT 'A', athlete_id, name FROM stg_a_clean;

INSERT INTO stg_name_norm (source, athlete_key, name)
SELECT 'B', athlete_id, name FROM stg_b_bio_clean;

UPDATE stg_name_norm SET name_core = name;

-- remove nicknames in quotes: 'Albert Ferdinand "Al" Zerhusen' -> 'Albert Ferdinand  Zerhusen'
-- (run twice: a few names have two quoted parts)
UPDATE stg_name_norm
SET name_core = substr(name_core, 1, instr(name_core, '"') - 1)
             || substr(name_core, instr(name_core, '"') + instr(substr(name_core, instr(name_core, '"') + 1), '"') + 1)
WHERE name_core LIKE '%"%"%';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('names: nicknames in quotes removed (name_core)', 'inconsistent representation',
        'Source A adds nicknames: Albert Ferdinand "Al" Zerhusen', changes());
UPDATE stg_name_norm
SET name_core = substr(name_core, 1, instr(name_core, '"') - 1)
             || substr(name_core, instr(name_core, '"') + instr(substr(name_core, instr(name_core, '"') + 1), '"') + 1)
WHERE name_core LIKE '%"%"%';

-- remove (...) parts: maiden / married names in A ('Cornelia Aalten (-Strannood)'), markers in B ('Yang Yang (A)')
-- (run three times: some names have more than one)
UPDATE stg_name_norm
SET name_core = substr(name_core, 1, instr(name_core, '(') - 1) || substr(name_core, instr(name_core, ')') + 1)
WHERE instr(name_core, '(') > 0 AND instr(name_core, ')') > instr(name_core, '(');
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('names: (...) parts removed (name_core)', 'inconsistent representation',
        'maiden/married names in A, disambiguation markers in B', changes());
UPDATE stg_name_norm
SET name_core = substr(name_core, 1, instr(name_core, '(') - 1) || substr(name_core, instr(name_core, ')') + 1)
WHERE instr(name_core, '(') > 0 AND instr(name_core, ')') > instr(name_core, '(');
UPDATE stg_name_norm
SET name_core = substr(name_core, 1, instr(name_core, '(') - 1) || substr(name_core, instr(name_core, ')') + 1)
WHERE instr(name_core, '(') > 0 AND instr(name_core, ')') > instr(name_core, '(');

UPDATE stg_name_norm SET name_core = trim(replace(replace(replace(name_core, '  ', ' '), '  ', ' '), '  ', ' '));

-- accents: unaccent() (registered helper function) + the character map from 00_setup.sql
UPDATE stg_name_norm SET name_ascii = unaccent(name_core);

CREATE TABLE stg_tmp_mapped AS
WITH RECURSIVE mapped(source, athlete_key, s, step) AS (
    SELECT source, athlete_key, name_ascii, 0 FROM stg_name_norm WHERE name_ascii GLOB '*[^ -~]*'
    UNION ALL
    SELECT m.source, m.athlete_key, replace(m.s, c.ch, c.repl), m.step + 1
    FROM mapped AS m JOIN stg_char_map AS c ON c.map_id = m.step + 1
)
SELECT source, athlete_key, s FROM mapped WHERE step = (SELECT MAX(map_id) FROM stg_char_map);

UPDATE stg_name_norm
SET name_ascii = t.s
FROM stg_tmp_mapped AS t
WHERE t.source = stg_name_norm.source AND t.athlete_key = stg_name_norm.athlete_key;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('names: letters without a decomposition mapped (ł, ø, ß, Cyrillic look-alikes, ...)',
        'inconsistent representation / typo', 'stg_char_map', changes());
DROP TABLE stg_tmp_mapped;

-- name_norm: lower case, punctuation -> space, single spaces
UPDATE stg_name_norm
SET name_norm = trim(replace(replace(replace(
        replace(replace(replace(replace(replace(replace(replace(lower(name_ascii),
            '.', ' '), ',', ' '), '''', ' '), '-', ' '), '"', ' '), '`', ' '), '/', ' '),
        '  ', ' '), '  ', ' '), '  ', ' '));

-- name_a_style (Source B only): Source A deleted every non-ASCII letter ('Dueñas' -> 'Dueas').
-- Doing the same to the B name makes the two representations comparable.
CREATE TABLE stg_tmp_a_style AS
WITH RECURSIVE chars(athlete_key, name, pos, out) AS (
    SELECT athlete_key, name_core, 1, '' FROM stg_name_norm WHERE source = 'B' AND name_core GLOB '*[^ -~]*'
    UNION ALL
    SELECT athlete_key, name, pos + 1,
           out || CASE WHEN substr(name, pos, 1) GLOB '[ -~]' THEN substr(name, pos, 1) ELSE '' END
    FROM chars WHERE pos <= length(name)
)
SELECT athlete_key, out FROM chars WHERE pos = length(name) + 1;

UPDATE stg_name_norm SET name_a_style = name_core WHERE source = 'B';
UPDATE stg_name_norm
SET name_a_style = t.out
FROM stg_tmp_a_style AS t
WHERE stg_name_norm.source = 'B' AND t.athlete_key = stg_name_norm.athlete_key;
DROP TABLE stg_tmp_a_style;

UPDATE stg_name_norm
SET name_a_style = trim(replace(replace(replace(
        replace(replace(replace(replace(replace(replace(replace(lower(name_a_style),
            '.', ' '), ',', ' '), '''', ' '), '-', ' '), '"', ' '), '`', ' '), '/', ' '),
        '  ', ' '), '  ', ' '), '  ', ' '))
WHERE source = 'B';

-- =====================================================================
-- Outliers: decisions from profiling (docs/findings.md). Real extreme values are kept, not changed.
-- The one clear error (Al Zerhusen, 28 kg in A, 82 kg in B) needs the other source and is repaired in
-- 05_inconsistency.sql.
-- =====================================================================

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'outliers kept: age > 65', 'outlier (kept: real)',
       'mostly Art Competitions, incl. works of artists who had died before the Games', COUNT(*)
FROM stg_a_clean WHERE age > 65;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'outliers kept: age < 12', 'outlier (kept: real)', 'young gymnasts, swimmers, figure skaters, coxswains', COUNT(*)
FROM stg_a_clean WHERE age < 12;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'outliers kept: height < 130 or > 220, weight < 30 or > 180 (athletes)', 'outlier (kept: real)',
       'same values in both sources (e.g. Yao Ming 226 cm), except Al Zerhusen', COUNT(DISTINCT athlete_id)
FROM stg_a_clean WHERE height < 130 OR height > 220 OR weight < 30 OR weight > 180;

-- =====================================================================
-- Checks (each logged; the expected value is 0)
-- =====================================================================

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: values that did not convert to a number', 'typing (expected 0)',
       'typeof() must be integer/real/null after cleaning', COUNT(*)
FROM (SELECT age AS v FROM stg_a_clean UNION ALL SELECT height FROM stg_a_clean UNION ALL SELECT weight FROM stg_a_clean
      UNION ALL SELECT height FROM stg_b_bio_clean UNION ALL SELECT weight FROM stg_b_bio_clean)
WHERE typeof(v) NOT IN ('integer', 'real', 'null');

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: names with double spaces left', 'inconsistent representation (expected 0)', NULL, COUNT(*)
FROM (SELECT name FROM stg_a_clean UNION ALL SELECT name FROM stg_b_bio_clean) WHERE name LIKE '%  %';

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: normalized names with non-ASCII letters left', 'inconsistent representation (expected 0)', NULL, COUNT(*)
FROM stg_name_norm WHERE name_norm GLOB '*[^ -~]*';

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: event gender not recognised', 'pattern violation (expected 0)', NULL, COUNT(*)
FROM (SELECT event_gender FROM stg_a_clean UNION ALL SELECT event_gender FROM stg_b_results_clean)
WHERE event_gender IS NULL;
