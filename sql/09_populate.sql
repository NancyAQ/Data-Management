-- 09_populate.sql
-- Fills the final tables of 08_schema.sql from the cleaned staging tables, in foreign-key order.
--
-- Which participations are loaded:
--   * Source A: every row (Games 1896-2016)
--   * Source B, Games 2018-2022: every row (Source A ends in 2016)
--   * Source B, Games 1896-2016: only rows for an event that Source A has at the same Games, and only if the person
--     has no Source A row for that event (athletes that A missed). Events that only B has (mostly demonstration
--     and non-medal events) are not loaded: 13 % of A's participations do not find their event name in B, so a B
--     event with a new name may be an A event written differently, and loading it would count the same event twice.
-- A participation that breaks the sex / event-gender rule of the trigger is not loaded; it stays in
-- stg_final_part with the reason (the two women who ran the 1896 men's marathon unofficially).

-- =====================================================================
-- 1. All candidate participations with their keys resolved (staging)
-- =====================================================================

-- event identity across the sources: sport (B names mapped to A's), gender, and the name in lower case without
-- accents, '×' written as 'x' (the same event key as in 06_entity_resolution.sql)
CREATE TABLE stg_final_part (
    source TEXT NOT NULL,
    source_row_id INTEGER NOT NULL,
    person_id INTEGER NOT NULL,
    games TEXT NOT NULL,
    year INTEGER NOT NULL,
    season TEXT NOT NULL,
    sport TEXT NOT NULL,
    event_gender TEXT NOT NULL,
    event_name TEXT NOT NULL,
    event_k TEXT NOT NULL,
    noc TEXT NOT NULL,
    team_name TEXT,
    medal TEXT,
    age INTEGER,
    city TEXT,
    reject_reason TEXT,              -- NULL = loaded
    PRIMARY KEY (source, source_row_id)
);

INSERT INTO stg_final_part (source, source_row_id, person_id, games, year, season, sport, event_gender, event_name,
                            event_k, noc, team_name, medal, age, city)
SELECT 'A', a.raw_id, p.person_id, a.games, a.year, a.season, a.sport, a.event_gender, a.event_name,
       replace(lower(unaccent(a.event_name)), '×', 'x'), a.noc, a.team_clean, a.medal, a.age, a.city
FROM stg_a_clean a JOIN stg_person p ON p.a_id = a.athlete_id;

CREATE INDEX idx_final_part_event ON stg_final_part (person_id, games, sport, event_gender, event_k);

-- the events Source A has at each Games
CREATE TABLE stg_tmp_a_games_event AS
SELECT DISTINCT games, sport, event_gender, event_k FROM stg_final_part WHERE source = 'A';
CREATE INDEX idx_tmp_a_games_event ON stg_tmp_a_games_event (games, sport, event_gender, event_k);

-- start date of each Games in Source B's games file ('23 July 2021', ' 9 February'), for the age of B athletes
CREATE TABLE stg_games_start (
    edition TEXT PRIMARY KEY,
    start_date TEXT
);

INSERT INTO stg_games_start (edition, start_date)
SELECT g.edition,
       printf('%04d-%02d-%02d',
              CASE WHEN length(trim(g.start_date)) - length(replace(trim(g.start_date), ' ', '')) = 2
                   THEN CAST(substr(trim(g.start_date), length(trim(g.start_date)) - 3) AS INTEGER)
                   ELSE CAST(g.year AS INTEGER) END,
              m.num,
              CAST(substr(trim(g.start_date), 1, instr(trim(g.start_date), ' ') - 1) AS INTEGER))
FROM stg_b_games g
JOIN stg_month m ON trim(g.start_date) LIKE '% ' || m.name || '%'
WHERE trim(g.start_date) <> '';

-- B edition of a Games label ('2020 Summer' -> '2020 Summer Olympics'; 1906 -> '1906 Intercalated')
CREATE TABLE stg_games_edition (
    games TEXT PRIMARY KEY,
    edition TEXT NOT NULL
);

INSERT INTO stg_games_edition (games, edition)
SELECT DISTINCT games, CASE WHEN games = '1906 Summer' THEN '1906 Intercalated' ELSE games || ' Olympics' END
FROM stg_b_results_clean;

-- Source B rows. Age = full years between the birth date and the start of the Games (only for exact birth dates).
INSERT INTO stg_final_part (source, source_row_id, person_id, games, year, season, sport, event_gender, event_name,
                            event_k, noc, team_name, medal, age, city)
SELECT 'B', r.raw_id, p.person_id, r.games, r.year, r.season, COALESCE(m.sport, r.sport), r.event_gender, r.event_name,
       replace(lower(unaccent(r.event_name)), '×', 'x'), r.noc, NULL, r.medal,
       CASE WHEN b.birth_precision = 'day' AND s.start_date IS NOT NULL
            THEN CAST(substr(s.start_date, 1, 4) AS INTEGER) - CAST(substr(b.birth_date, 1, 4) AS INTEGER)
                 - (substr(b.birth_date, 6, 5) > substr(s.start_date, 6, 5)) END,
       CASE WHEN r.year >= 2018 THEN g.city END
FROM stg_b_results_clean r
JOIN stg_person p ON p.b_id = r.athlete_id
JOIN stg_b_bio_clean b ON b.athlete_id = r.athlete_id
LEFT JOIN stg_sport_map m ON m.b_sport = r.sport
LEFT JOIN stg_games_edition e ON e.games = r.games
LEFT JOIN stg_games_start s ON s.edition = e.edition
LEFT JOIN stg_b_games g ON g.edition = e.edition
WHERE r.year >= 2018
   OR (EXISTS (SELECT 1 FROM stg_tmp_a_games_event x
               WHERE x.games = r.games AND x.sport = COALESCE(m.sport, r.sport) AND x.event_gender = r.event_gender
                 AND x.event_k = replace(lower(unaccent(r.event_name)), '×', 'x'))
       AND NOT EXISTS (SELECT 1 FROM stg_final_part f
                       WHERE f.source = 'A' AND f.person_id = p.person_id AND f.games = r.games
                         AND f.sport = COALESCE(m.sport, r.sport) AND f.event_gender = r.event_gender
                         AND f.event_k = replace(lower(unaccent(r.event_name)), '×', 'x')));

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'populate: candidate participations from Source ' || source, 'data integration',
       CASE source WHEN 'A' THEN 'all rows, 1896-2016'
                   ELSE '2018-2022: ' || SUM(year >= 2018) || ', 1896-2016 (A event, person missing in A): '
                        || SUM(year <= 2016) END,
       COUNT(*)
FROM stg_final_part GROUP BY source;

-- B rows of 1896-2016 that were not taken (event not in A at that Games, or the person already has the A row)
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'populate: Source B rows 1896-2016 not loaded', 'data integration',
       'the event is not in Source A at that Games, or the same participation comes from Source A',
       (SELECT COUNT(*) FROM stg_b_results_clean WHERE year <= 2016)
       - (SELECT COUNT(*) FROM stg_final_part WHERE source = 'B' AND year <= 2016);

-- the trigger's rule, checked before the insert so the bad rows can be logged instead of stopping the load
UPDATE stg_final_part
SET reject_reason = 'sex does not match the event gender'
WHERE EXISTS (SELECT 1 FROM stg_person p
              WHERE p.person_id = stg_final_part.person_id
                AND ((stg_final_part.event_gender = 'M' AND p.sex = 'F')
                     OR (stg_final_part.event_gender = 'W' AND p.sex = 'M')))
  AND NOT (sport = 'Rowing' AND (event_name LIKE '%Eights%' OR event_name LIKE '%Coxed%'));
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('populate: participations rejected by the sex / event-gender rule', 'constraint (trigger)',
        'see stg_final_part.reject_reason', changes());

-- two staging rows that become the same participation (same person, Games and event)
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: duplicate (person, Games, event) among the loaded rows', 'key (expected 0)', NULL, COUNT(*)
FROM (SELECT 1 FROM stg_final_part WHERE reject_reason IS NULL
      GROUP BY person_id, games, sport, event_gender, event_k HAVING COUNT(*) > 1);

DROP TABLE stg_tmp_a_games_event;

-- =====================================================================
-- 2. Entities
-- =====================================================================

INSERT INTO country (noc, region, notes)
SELECT noc, region, notes FROM stg_country ORDER BY noc;

INSERT INTO sport (name)
SELECT DISTINCT sport FROM stg_final_part WHERE reject_reason IS NULL ORDER BY sport;

-- games: host NOC from Source B's games file; the 1906 Intercalated Games are not counted by the IOC
INSERT INTO games (year, season, host_noc, is_official)
SELECT f.year, f.season, g.country_noc, f.year <> 1906
FROM (SELECT DISTINCT year, season, games FROM stg_final_part WHERE reject_reason IS NULL) AS f
LEFT JOIN stg_games_edition e ON e.games = f.games
LEFT JOIN stg_b_games g ON g.edition = e.edition
ORDER BY f.year, f.season;

-- events: one per (sport, gender, event key); the name is Source A's if A has the event, else Source B's
CREATE TABLE stg_event_key (
    event_id INTEGER PRIMARY KEY,
    sport TEXT NOT NULL,
    event_gender TEXT NOT NULL,
    event_k TEXT NOT NULL,
    name TEXT NOT NULL,
    UNIQUE (sport, event_gender, event_k)
);

INSERT INTO stg_event_key (sport, event_gender, event_k, name)
SELECT sport, event_gender, event_k, MIN(event_name)
FROM stg_final_part WHERE reject_reason IS NULL AND source = 'A'
GROUP BY sport, event_gender, event_k ORDER BY sport, event_gender, event_k;

INSERT INTO stg_event_key (sport, event_gender, event_k, name)
SELECT sport, event_gender, event_k, MIN(event_name)
FROM stg_final_part f WHERE reject_reason IS NULL AND source = 'B'
  AND NOT EXISTS (SELECT 1 FROM stg_event_key k
                  WHERE k.sport = f.sport AND k.event_gender = f.event_gender AND k.event_k = f.event_k)
GROUP BY sport, event_gender, event_k ORDER BY sport, event_gender, event_k;

INSERT INTO event (event_id, sport_id, gender, name)
SELECT k.event_id, s.sport_id, k.event_gender, k.name
FROM stg_event_key k JOIN sport s ON s.name = k.sport;

-- athletes: the persons of entity resolution that have at least one loaded participation
-- (birth_year_source 'A (from age)' -> 'A': a Source A birth year is always year - age)
INSERT INTO athlete (athlete_id, name, sex, birth_year, height_cm, weight_kg, source_a_id, source_b_id,
                     birth_year_source, height_source, weight_source)
SELECT p.person_id, p.name, p.sex, p.birth_year, p.height, p.weight, p.a_id, p.b_id,
       CASE WHEN p.birth_year_source LIKE 'A%' THEN 'A' ELSE p.birth_year_source END, p.height_source, p.weight_source
FROM stg_person p
WHERE EXISTS (SELECT 1 FROM stg_final_part f WHERE f.person_id = p.person_id AND f.reject_reason IS NULL)
ORDER BY p.person_id;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'populate: persons not loaded (no participation left)', 'data integration',
       'Source B athletes whose only events are not in Source A, and the rejected rows', COUNT(*)
FROM stg_person p WHERE NOT EXISTS (SELECT 1 FROM athlete a WHERE a.athlete_id = p.person_id);

INSERT INTO athlete_imputed (athlete_id, attribute, value, method)
SELECT i.person_id, 'height_cm', i.height_imputed, i.height_method
FROM stg_person_imputed i JOIN athlete a ON a.athlete_id = i.person_id
WHERE i.height_imputed IS NOT NULL;

INSERT INTO athlete_imputed (athlete_id, attribute, value, method)
SELECT i.person_id, 'weight_kg', i.weight_imputed, i.weight_method
FROM stg_person_imputed i JOIN athlete a ON a.athlete_id = i.person_id
WHERE i.weight_imputed IS NOT NULL;

-- =====================================================================
-- 3. Relationships
-- =====================================================================

-- attends: the age from Source A if there is one (A gives it), else the age computed from B's birth date
INSERT INTO athlete_games (athlete_id, games_id, age)
SELECT f.person_id, g.games_id,
       COALESCE(MAX(CASE WHEN f.source = 'A' THEN f.age END), MAX(CASE WHEN f.source = 'B' THEN f.age END))
FROM stg_final_part f
JOIN games g ON g.year = f.year AND g.season = f.season
WHERE f.reject_reason IS NULL
GROUP BY f.person_id, g.games_id;

-- held: city from Source A (1896-2016) or from Source B's games file (2018-2022)
INSERT INTO games_event (games_id, event_id, city)
SELECT g.games_id, k.event_id, MIN(f.city)
FROM stg_final_part f
JOIN games g ON g.year = f.year AND g.season = f.season
JOIN stg_event_key k ON k.sport = f.sport AND k.event_gender = f.event_gender AND k.event_k = f.event_k
WHERE f.reject_reason IS NULL
GROUP BY g.games_id, k.event_id;

INSERT INTO participation (athlete_id, games_id, event_id, noc, team_name, medal, source, source_row_id)
SELECT f.person_id, g.games_id, k.event_id, f.noc, f.team_name, f.medal, f.source, f.source_row_id
FROM stg_final_part f
JOIN games g ON g.year = f.year AND g.season = f.season
JOIN stg_event_key k ON k.sport = f.sport AND k.event_gender = f.event_gender AND k.event_k = f.event_k
WHERE f.reject_reason IS NULL
ORDER BY g.games_id, k.event_id, f.person_id;

-- =====================================================================
-- 4. Pairs for manual review (app)
-- =====================================================================

-- A and B athletes with a similar name in the same event whose words do not all match (06: decision 'review')
INSERT OR IGNORE INTO match_candidate (athlete_id_1, athlete_id_2, jaccard, edit_distance, reason)
SELECT MIN(pa.person_id, pb.person_id), MAX(pa.person_id, pb.person_id), m.jaccard, m.edit_distance,
       'A and B: similar name, same event, a word differs'
FROM stg_athlete_match m
JOIN stg_person pa ON pa.a_id = m.a_id
JOIN stg_person pb ON pb.b_id = m.b_id
JOIN athlete x ON x.athlete_id = pa.person_id
JOIN athlete y ON y.athlete_id = pb.person_id
WHERE m.decision = 'review' AND pa.person_id <> pb.person_id;

-- two Source A ids that both match one Source B athlete and never were at the same Games (06, section 8)
-- CROSS JOIN (SQLite: keeps the join order) so the 8 pairs are read first; with JOIN the planner started from the
-- 135,000 A profiles and the statement ran for more than 15 minutes
INSERT OR IGNORE INTO match_candidate (athlete_id_1, athlete_id_2, jaccard, edit_distance, reason)
SELECT MIN(p1.person_id, p2.person_id), MAX(p1.person_id, p2.person_id), NULL,
       levenshtein(n1.name_match, n2.name_match), 'possible duplicate within Source A'
FROM stg_er_within_source w
CROSS JOIN stg_person p1
CROSS JOIN stg_person p2
CROSS JOIN stg_athlete_profile n1
CROSS JOIN stg_athlete_profile n2
CROSS JOIN athlete x
CROSS JOIN athlete y
WHERE p1.a_id = w.key1 AND p2.a_id = w.key2
  AND n1.source = 'A' AND n1.athlete_key = w.key1
  AND n2.source = 'A' AND n2.athlete_key = w.key2
  AND x.athlete_id = p1.person_id AND y.athlete_id = p2.person_id
  AND p1.person_id <> p2.person_id;

-- =====================================================================
-- 5. Checks and row counts
-- =====================================================================

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: foreign key violations in the final tables', 'foreign keys (expected 0)', 'pragma_foreign_key_check',
       COUNT(*)
FROM pragma_foreign_key_check;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: staging rows to load vs. participation rows, Source ' || f.source, 'row-count reconciliation (expected 0)',
       COUNT(*) || ' to load, ' || (SELECT COUNT(*) FROM participation p WHERE p.source = f.source) || ' loaded',
       COUNT(*) - (SELECT COUNT(*) FROM participation p WHERE p.source = f.source)
FROM stg_final_part f WHERE f.reject_reason IS NULL GROUP BY f.source;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'final: ' || t, 'final tables', NULL, n
FROM (SELECT 'country' AS t, COUNT(*) AS n FROM country UNION ALL
      SELECT 'sport', COUNT(*) FROM sport UNION ALL
      SELECT 'event', COUNT(*) FROM event UNION ALL
      SELECT 'games', COUNT(*) FROM games UNION ALL
      SELECT 'games_event', COUNT(*) FROM games_event UNION ALL
      SELECT 'athlete', COUNT(*) FROM athlete UNION ALL
      SELECT 'athlete_imputed', COUNT(*) FROM athlete_imputed UNION ALL
      SELECT 'athlete_games', COUNT(*) FROM athlete_games UNION ALL
      SELECT 'participation', COUNT(*) FROM participation UNION ALL
      SELECT 'match_candidate', COUNT(*) FROM match_candidate);
