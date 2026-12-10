-- 05_inconsistency.sql
-- Inconsistencies found in profiling (Lecture 7: violations of key constraints, functional dependencies and
-- inclusion dependencies) and how each one is repaired:
--   * deletion-based repair: delete tuples until the constraint holds
--   * update-based repair:   change values until the constraint holds (preferred when the right value is known)
--   * insertion:             for an inclusion dependency R[X] ⊆ S[Y], add the missing tuple to S
-- Finding a minimal repair is NP-hard in general, so simple deterministic rules are used (best medal,
-- majority value, domain knowledge) and every change is recorded in stg_dq_changed_values / stg_dq_removed_rows.
-- FD violations that describe real-world facts are not repaired: they change the schema (docs/design.md).

-- =====================================================================
-- 1. FD result_id -> is_team_sport (Source B)
-- 2022 Women's Monobob: every athlete appears twice, once with is_team_sport = 1 and once with 0
-- (20 + 20 rows). A majority vote is a tie, so the value comes from domain knowledge: monobob is a
-- one-person bobsleigh event -> 0. Update-based repair; afterwards the key rule in step 2 keeps one row
-- per athlete.
-- =====================================================================

INSERT INTO stg_dq_changed_values (source, raw_id, column_name, old_value, new_value, repair_type, reason)
SELECT 'stg_b_event_results', raw_id, 'isTeamSport', 'True', 'False', 'update-based',
       'FD result_id -> is_team_sport violated (tie 20/20); monobob is an individual event'
FROM stg_b_results_clean
WHERE result_id IN (SELECT result_id FROM stg_b_results_clean GROUP BY result_id HAVING COUNT(DISTINCT is_team_sport) > 1)
  AND event = 'Monobob, Women' AND is_team_sport = 1;

UPDATE stg_b_results_clean SET is_team_sport = 0
WHERE result_id IN (SELECT result_id FROM stg_b_results_clean GROUP BY result_id HAVING COUNT(DISTINCT is_team_sport) > 1)
  AND event = 'Monobob, Women' AND is_team_sport = 1;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B: FD result_id -> is_team_sport repaired', 'FD violation: update-based repair (domain knowledge)',
        '2022 Monobob listed as team and individual', changes());

-- =====================================================================
-- 2. Key violations: one row per participation
-- A participation is (athlete, Games, event). Both sources have several rows for some of them:
--   A: 89 groups where e.g. one row has a medal and the other 'NA', or the team differs;
--   B: athletes listed once per match / round in early tournaments (1900 Polo), and the Monobob rows above.
-- Rule (deletion-based, minimal: only the extra rows are deleted, each group keeps exactly one row):
--   keep the row with the best medal (Gold > Silver > Bronze > none), then (B) the best final position
--   (a plain number before heat positions like '3 h1 r2/3' and codes like 'DNF'), then the first raw_id.
-- =====================================================================

INSERT INTO stg_dq_removed_rows (source, raw_id, reason)
SELECT 'stg_a_athlete_events', raw_id,
       'key (athlete, Games, event) violated: kept raw_id ' || kept_raw_id || ' (better or equal medal)'
FROM (SELECT raw_id,
             ROW_NUMBER() OVER w AS rn,
             FIRST_VALUE(raw_id) OVER w AS kept_raw_id
      FROM stg_a_clean
      WINDOW w AS (PARTITION BY athlete_id, games, event
                   ORDER BY CASE medal WHEN 'Gold' THEN 1 WHEN 'Silver' THEN 2 WHEN 'Bronze' THEN 3 ELSE 4 END,
                            raw_id))
WHERE rn > 1;

DELETE FROM stg_a_clean
WHERE raw_id IN (SELECT raw_id FROM stg_dq_removed_rows
                 WHERE source = 'stg_a_athlete_events' AND reason LIKE 'key (athlete, Games, event)%');
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('A: key (athlete, Games, event) violations', 'key violation: deletion-based repair',
        'one row per participation; the row with the best medal is kept', changes());

INSERT INTO stg_dq_removed_rows (source, raw_id, reason)
SELECT 'stg_b_event_results', raw_id,
       'key (athlete, Games, sport, event) violated: kept raw_id ' || kept_raw_id || ' (better or equal result)'
FROM (SELECT raw_id,
             ROW_NUMBER() OVER w AS rn,
             FIRST_VALUE(raw_id) OVER w AS kept_raw_id
      FROM stg_b_results_clean
      WINDOW w AS (PARTITION BY athlete_id, games, sport, event
                   ORDER BY CASE medal WHEN 'Gold' THEN 1 WHEN 'Silver' THEN 2 WHEN 'Bronze' THEN 3 ELSE 4 END,
                            CASE WHEN ltrim(pos, '=') GLOB '[0-9]*' AND NOT ltrim(pos, '=') GLOB '*[^0-9]*'
                                 THEN 0 ELSE 1 END,
                            CASE WHEN ltrim(pos, '=') GLOB '[0-9]*' THEN CAST(ltrim(pos, '=') AS INTEGER) ELSE 9999 END,
                            raw_id))
WHERE rn > 1;

DELETE FROM stg_b_results_clean
WHERE raw_id IN (SELECT raw_id FROM stg_dq_removed_rows
                 WHERE source = 'stg_b_event_results' AND reason LIKE 'key (athlete, Games, sport, event)%');
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B: key (athlete, Games, sport, event) violations', 'key violation: deletion-based repair',
        'one row per participation; best medal, then best final position is kept', changes());

-- =====================================================================
-- 3. Inclusion dependencies on NOC codes
--   A.athlete_events[NOC] ⊆ A.noc_regions[NOC]   violated by SGP (349 rows)
--   B.event_results[NOC] ⊆ A.noc_regions[NOC]    violated by ROC, SGP, LBN, EOR, COR
-- Deleting the athletes' rows would lose real participations. Instead the referenced relation is completed:
-- the integrated country table = Source A's NOC list + the NOCs that only Source B knows (insertion).
-- =====================================================================

CREATE TABLE stg_country (
    noc TEXT PRIMARY KEY,
    region TEXT,          -- country / region the NOC belongs to; NULL for teams that are not a country
    notes TEXT,
    source TEXT NOT NULL  -- 'A', or 'B' when only Source B lists the NOC
);

-- Source A; 'NA' in region is a missing value -> NULL (ROT refugee team, TUV, UNK unknown)
INSERT INTO stg_country (noc, region, notes, source)
SELECT noc, NULLIF(region, 'NA'), NULLIF(notes, ''), 'A' FROM stg_a_noc_regions;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('country: NOC list of Source A', 'integration', 'region NA -> NULL for 3 non-country teams', changes());

-- Source B's country file has its own key violation: ROC appears twice ('ROC', 'Russian Olympic Committee').
-- Rule: keep the longer (more descriptive) name.
INSERT INTO stg_dq_removed_rows (source, raw_id, reason)
SELECT 'stg_b_country', c.raw_id, 'key noc violated in B country file: kept the longer name'
FROM stg_b_country c
WHERE EXISTS (SELECT 1 FROM stg_b_country d
              WHERE d.noc = c.noc AND (length(d.country) > length(c.country)
                                       OR (length(d.country) = length(c.country) AND d.raw_id < c.raw_id)));
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B country: duplicate key ROC', 'key violation: deletion-based repair', 'kept "Russian Olympic Committee"',
        changes());

-- NOCs only in Source B: region = the Source A region with the same name if there is one
-- (Lebanon, Singapore), else a small mapping from domain knowledge, else NULL (not a country).
INSERT INTO stg_country (noc, region, notes, source)
SELECT c.noc,
       COALESCE((SELECT MIN(a.region) FROM stg_a_noc_regions a WHERE a.region = c.country),
                CASE c.noc WHEN 'ROC' THEN 'Russia' END),
       c.country,
       'B'
FROM stg_b_country c
WHERE NOT EXISTS (SELECT 1 FROM stg_country x WHERE x.noc = c.noc)
  AND c.raw_id NOT IN (SELECT raw_id FROM stg_dq_removed_rows WHERE source = 'stg_b_country');
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('country: NOCs only in Source B added', 'inclusion dependency: repair by insertion',
        'SGP, LBN, ROC, EOR, COR, AIN, MIX', changes());

-- B bio rows use one more code that is in no country file: IFR (International Federation Representative,
-- 2 athletes). Same repair: insert it, with the description from the bio row.
INSERT INTO stg_country (noc, region, notes, source)
SELECT DISTINCT b.noc, NULL, 'International Federation Representative', 'B'
FROM stg_b_bio_clean b
WHERE NOT EXISTS (SELECT 1 FROM stg_country c WHERE c.noc = b.noc);
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('country: NOC used only in B bio added', 'inclusion dependency: repair by insertion', 'IFR', changes());

-- Source A stores Tuvalu as region 'NA' with notes 'Tuvalu'. Unlike ROT (refugees) and UNK (unknown), Tuvalu is
-- a country, so the missing region is clear from the notes: update-based repair.
INSERT INTO stg_dq_changed_values (source, raw_id, column_name, old_value, new_value, repair_type, reason)
SELECT 'stg_a_noc_regions', raw_id, 'region', region, notes, 'update-based',
       'region NA but notes name a country'
FROM stg_a_noc_regions WHERE noc = 'TUV' AND region = 'NA';
UPDATE stg_country SET region = notes WHERE noc = 'TUV' AND region IS NULL;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('country: Tuvalu region NA -> Tuvalu', 'missing value: update-based repair', NULL, changes());

-- =====================================================================
-- 3b. Sport names: inconsistent representation between the sources
-- Source B splits some sports of Source A into disciplines ('Cycling Road', 'Cycling Track' -> A 'Cycling') or uses
-- the newer name ('Artistic Swimming', renamed in 2017 -> A 'Synchronized Swimming'). Found by comparing the
-- sports of matched athletes at the same Games. A's names are used for the integrated data: A cannot be split
-- into disciplines without parsing every event name, B can always be mapped up. Sports that exist only in B
-- (demonstration sports such as 'Ballooning', new ones such as 'Skateboarding') keep their B name.
-- =====================================================================

CREATE TABLE stg_sport_map (
    b_sport TEXT PRIMARY KEY,
    sport TEXT NOT NULL      -- the name used in Source A
);

INSERT INTO stg_sport_map (b_sport, sport) VALUES
    ('Artistic Gymnastics', 'Gymnastics'),
    ('Artistic Swimming', 'Synchronized Swimming'),
    ('Basque pelota', 'Basque Pelota'),
    ('Canoe Marathon', 'Canoeing'),
    ('Canoe Slalom', 'Canoeing'),
    ('Canoe Sprint', 'Canoeing'),
    ('Cycling BMX Freestyle', 'Cycling'),
    ('Cycling BMX Racing', 'Cycling'),
    ('Cycling Mountain Bike', 'Cycling'),
    ('Cycling Road', 'Cycling'),
    ('Cycling Track', 'Cycling'),
    ('Equestrian Dressage', 'Equestrianism'),
    ('Equestrian Driving', 'Equestrianism'),
    ('Equestrian Eventing', 'Equestrianism'),
    ('Equestrian Jumping', 'Equestrianism'),
    ('Equestrian Vaulting', 'Equestrianism'),
    ('Marathon Swimming', 'Swimming');

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'sport names: B rows whose sport is written differently than in A', 'inconsistent representation',
       'mapped with stg_sport_map (17 names)', COUNT(*)
FROM stg_b_results_clean r JOIN stg_sport_map m ON m.b_sport = r.sport;

-- =====================================================================
-- 4. Inclusion dependency B.event_results[athlete_id] ⊆ B.athlete_bio[athlete_id]
-- 6 athlete ids (7 rows, one of them a 1936 bronze medal) have results but no bio row.
-- Repair by insertion: a stub bio row with the name and NOC from the results file and the sex from the event
-- (Men -> M, Women -> F). For an Open event the sex is taken from a Source A athlete with exactly the same name
-- at the same Games, if there is exactly one. Everything else stays unknown (NULL).
-- =====================================================================

INSERT INTO stg_b_bio_clean (athlete_id, raw_id, origin, name, noc, sex)
SELECT r.athlete_id, NULL,
       'stub from results raw_id ' || MIN(r.raw_id),
       MIN(r.athlete_name),
       MIN(r.noc),
       COALESCE(MIN(CASE r.event_gender WHEN 'M' THEN 'M' WHEN 'W' THEN 'F' END),
                (SELECT MIN(a.sex) FROM stg_a_clean a
                 WHERE a.name = MIN(r.athlete_name) AND a.games = MIN(r.games)
                 HAVING COUNT(DISTINCT a.athlete_id) = 1))
FROM stg_b_results_clean r
WHERE NOT EXISTS (SELECT 1 FROM stg_b_bio_clean b WHERE b.athlete_id = r.athlete_id)
GROUP BY r.athlete_id;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B: athletes with results but no bio row', 'inclusion dependency: repair by insertion',
        'stub bio rows: name from results, sex from event gender (or the same-name Source A athlete)', changes());

-- =====================================================================
-- 5. Tuple-level constraint: a plausible body mass index
-- BMI = weight / height² must be at least 12 for an adult athlete (the lightest real cases in the data are
-- gymnasts at about 13.7). Values above 50 are real (super-heavyweight lifters, judoka), the same in both sources.
-- Below 12 there are two athletes: Al Zerhusen (A: 183 cm, 28 kg; B: 82 kg) and Léia Silva (169 cm, 30 kg in
-- both sources). The weight is the impossible value -> update-based repair to NULL (unknown).
-- Zerhusen's weight is filled again from Source B when the two records are merged (07_entity_resolution.sql).
-- =====================================================================

INSERT INTO stg_dq_changed_values (source, raw_id, column_name, old_value, new_value, repair_type, reason)
SELECT 'stg_a_athlete_events', raw_id, 'Weight', weight, NULL, 'update-based (to NULL)',
       'BMI ' || ROUND(weight / ((height / 100) * (height / 100)), 1) || ' below 12: impossible weight'
FROM stg_a_clean WHERE weight / ((height / 100) * (height / 100)) < 12;
UPDATE stg_a_clean SET weight = NULL WHERE weight / ((height / 100) * (height / 100)) < 12;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('A: weight with BMI < 12 -> NULL', 'tuple-level constraint violation: update-based repair', NULL, changes());

INSERT INTO stg_dq_changed_values (source, raw_id, column_name, old_value, new_value, repair_type, reason)
SELECT 'stg_b_athlete_bio', raw_id, 'weight', weight, NULL, 'update-based (to NULL)',
       'BMI ' || ROUND(weight / ((height / 100) * (height / 100)), 1) || ' below 12: impossible weight'
FROM stg_b_bio_clean WHERE weight / ((height / 100) * (height / 100)) < 12;
UPDATE stg_b_bio_clean SET weight = NULL WHERE weight / ((height / 100) * (height / 100)) < 12;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('B: weight with BMI < 12 -> NULL', 'tuple-level constraint violation: update-based repair', NULL, changes());

-- =====================================================================
-- 6. FD violations that are real-world facts: not repaired, they shape the schema
-- =====================================================================

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'A: FD Games -> City violated (kept)', 'FD violation, real-world: separate games_city table',
       '1956 Summer was held in Melbourne and (equestrian) Stockholm', COUNT(*)
FROM (SELECT games FROM stg_a_clean GROUP BY games HAVING COUNT(DISTINCT city) > 1);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'A: FD athlete -> NOC violated (kept)', 'FD violation, real-world: NOC stored per participation',
       'athletes who competed for different countries', COUNT(*)
FROM (SELECT athlete_id FROM stg_a_clean GROUP BY athlete_id HAVING COUNT(DISTINCT noc) > 1);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'A: FD team -> NOC violated (kept)', 'FD violation, real-world: team name stored per participation',
       'mixed teams of early Games', COUNT(*)
FROM (SELECT team FROM stg_a_clean GROUP BY team HAVING COUNT(DISTINCT noc) > 1);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'B: FD (athlete, Games) -> NOC violated (kept)', 'FD violation, real-world: NOC stored per participation',
       '1900 tennis doubles / polo teams with partners from other countries', COUNT(*)
FROM (SELECT athlete_id, games FROM stg_b_results_clean GROUP BY athlete_id, games HAVING COUNT(DISTINCT noc) > 1);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'B: FD athlete_id -> name in results violated (kept)', 'FD violation, real-world: name changes',
       'maiden / married names; the bio name is the canonical name', COUNT(*)
FROM (SELECT r.athlete_id FROM stg_b_results_clean r JOIN stg_b_bio_clean b ON b.athlete_id = r.athlete_id
      WHERE r.athlete_name <> b.name GROUP BY r.athlete_id);

-- =====================================================================
-- 7. Checks (expected 0)
-- =====================================================================

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: key (athlete, Games, event) violations left in A', 'key (expected 0)', NULL, COUNT(*)
FROM (SELECT 1 FROM stg_a_clean GROUP BY athlete_id, games, event HAVING COUNT(*) > 1);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: key (athlete, Games, sport, event) violations left in B', 'key (expected 0)', NULL, COUNT(*)
FROM (SELECT 1 FROM stg_b_results_clean GROUP BY athlete_id, games, sport, event HAVING COUNT(*) > 1);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: NOC codes not in the country table', 'inclusion dependency (expected 0)', NULL, COUNT(*)
FROM (SELECT noc FROM stg_a_clean UNION SELECT noc FROM stg_b_results_clean UNION SELECT noc FROM stg_b_bio_clean) AS n
WHERE NOT EXISTS (SELECT 1 FROM stg_country c WHERE c.noc = n.noc);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: B results without a bio row', 'inclusion dependency (expected 0)', NULL, COUNT(*)
FROM stg_b_results_clean r WHERE NOT EXISTS (SELECT 1 FROM stg_b_bio_clean b WHERE b.athlete_id = r.athlete_id);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: B FD result_id -> sport, event, is_team_sport violations', 'FD (expected 0)', NULL, COUNT(*)
FROM (SELECT result_id FROM stg_b_results_clean GROUP BY result_id
      HAVING COUNT(DISTINCT sport) > 1 OR COUNT(DISTINCT event) > 1 OR COUNT(DISTINCT is_team_sport) > 1);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: mapped sport names missing from Source A', 'inconsistent representation (expected 0)', NULL, COUNT(*)
FROM stg_sport_map m WHERE NOT EXISTS (SELECT 1 FROM stg_a_clean a WHERE a.sport = m.sport);
