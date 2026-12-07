-- 02_profile.sql
-- Read-only profiling of the raw staging tables. Nothing is changed here.
-- Run with:  python src/run_sql.py sql/02_profile.sql
-- The results are written up in docs/findings.md, grouped by the noise types of Lecture 7:
--   missing values, typo / pattern violation, inconsistent representation, outlier, duplicates,
--   constraint violation (key, functional dependency, inclusion dependency).
-- Source A marks missing values with 'NA', Source B with an empty string.

-- ======================================================================
-- 1. Row counts
-- ======================================================================

-- name: P01 row counts
SELECT 'A athlete_events' AS tbl, COUNT(*) AS n_rows, COUNT(DISTINCT id) AS n_athletes FROM stg_a_athlete_events
UNION ALL SELECT 'A noc_regions', COUNT(*), NULL FROM stg_a_noc_regions
UNION ALL SELECT 'B athlete_bio', COUNT(*), COUNT(DISTINCT athlete_id) FROM stg_b_athlete_bio
UNION ALL SELECT 'B event_results', COUNT(*), COUNT(DISTINCT athlete_id) FROM stg_b_event_results;

-- ======================================================================
-- 2. Missing values
-- ======================================================================

-- name: P02 missing values per column, Source A
SELECT COUNT(*) AS n_rows,
       COUNT(*) FILTER (WHERE age    IN ('NA', '')) AS age_missing,
       COUNT(*) FILTER (WHERE height IN ('NA', '')) AS height_missing,
       COUNT(*) FILTER (WHERE weight IN ('NA', '')) AS weight_missing,
       COUNT(*) FILTER (WHERE medal  IN ('NA', '')) AS medal_na,
       COUNT(*) FILTER (WHERE name   IN ('NA', '')) AS name_missing,
       COUNT(*) FILTER (WHERE noc    IN ('NA', '')) AS noc_missing
FROM stg_a_athlete_events;

-- name: P03 missing values per column, Source B bio
SELECT COUNT(*) AS n_rows,
       COUNT(*) FILTER (WHERE born   = '') AS born_missing,
       COUNT(*) FILTER (WHERE height = '') AS height_missing,
       COUNT(*) FILTER (WHERE weight = '') AS weight_missing,
       COUNT(*) FILTER (WHERE country_noc = '') AS noc_missing,
       COUNT(*) FILTER (WHERE name = '') AS name_missing
FROM stg_b_athlete_bio;

-- name: P04 missing values per column, Source B event results
SELECT COUNT(*) AS n_rows,
       COUNT(*) FILTER (WHERE medal = '') AS medal_empty,
       COUNT(*) FILTER (WHERE pos = '') AS pos_missing,
       COUNT(*) FILTER (WHERE country_noc = '') AS noc_missing,
       COUNT(*) FILTER (WHERE athlete_id = '') AS athlete_id_missing
FROM stg_b_event_results;

-- Selection-bias check (Lectures 6-7): is missingness spread evenly, or concentrated in some decades / sports?
-- name: P05 share of missing Age / Height / Weight per decade, Source A (rows)
SELECT (CAST(year AS INTEGER) / 10) * 10 AS decade,
       COUNT(*) AS n_rows,
       ROUND(100.0 * SUM(age = 'NA') / COUNT(*), 1)    AS pct_age_missing,
       ROUND(100.0 * SUM(height = 'NA') / COUNT(*), 1) AS pct_height_missing,
       ROUND(100.0 * SUM(weight = 'NA') / COUNT(*), 1) AS pct_weight_missing
FROM stg_a_athlete_events
GROUP BY decade
ORDER BY decade;

-- name: P06 sports with the highest share of missing Height, Source A (at least 1000 rows)
SELECT sport, COUNT(*) AS n_rows,
       ROUND(100.0 * SUM(height = 'NA') / COUNT(*), 1) AS pct_height_missing,
       ROUND(100.0 * SUM(weight = 'NA') / COUNT(*), 1) AS pct_weight_missing,
       MIN(CAST(year AS INTEGER)) AS first_year
FROM stg_a_athlete_events
GROUP BY sport
HAVING COUNT(*) >= 1000
ORDER BY pct_height_missing DESC
LIMIT 12;

-- name: P07 sports with the lowest share of missing Height, Source A (at least 1000 rows)
SELECT sport, COUNT(*) AS n_rows,
       ROUND(100.0 * SUM(height = 'NA') / COUNT(*), 1) AS pct_height_missing
FROM stg_a_athlete_events
GROUP BY sport
HAVING COUNT(*) >= 1000
ORDER BY pct_height_missing ASC
LIMIT 5;

-- name: P08 share of missing Height per decade, Source B bio (by decade of birth)
SELECT (CAST(substr(born, -4) AS INTEGER) / 10) * 10 AS birth_decade,
       COUNT(*) AS n_athletes,
       ROUND(100.0 * SUM(height = '') / COUNT(*), 1) AS pct_height_missing,
       ROUND(100.0 * SUM(weight = '') / COUNT(*), 1) AS pct_weight_missing
FROM stg_b_athlete_bio
WHERE born GLOB '*[0-9][0-9][0-9][0-9]'
GROUP BY birth_decade
ORDER BY birth_decade;

-- ======================================================================
-- 3. Outliers
-- ======================================================================

-- name: P09 overall min / max of Age, Height, Weight, Source A
-- (FILTER per column: CAST('NA' AS INTEGER) is 0 in SQLite, so 'NA' must be excluded before the cast)
SELECT MIN(CAST(age AS INTEGER))  FILTER (WHERE age <> 'NA')    AS min_age,
       MAX(CAST(age AS INTEGER))  FILTER (WHERE age <> 'NA')    AS max_age,
       MIN(CAST(height AS REAL))  FILTER (WHERE height <> 'NA') AS min_height,
       MAX(CAST(height AS REAL))  FILTER (WHERE height <> 'NA') AS max_height,
       MIN(CAST(weight AS REAL))  FILTER (WHERE weight <> 'NA') AS min_weight,
       MAX(CAST(weight AS REAL))  FILTER (WHERE weight <> 'NA') AS max_weight
FROM stg_a_athlete_events;

-- rough percentiles with NTILE(100): the boundary values of the 1st and 100th percentile buckets
-- name: P10 height percentiles, Source A (one value per athlete)
WITH h AS (
    SELECT DISTINCT id, CAST(height AS REAL) AS height FROM stg_a_athlete_events WHERE height <> 'NA'
), t AS (
    SELECT height, NTILE(100) OVER (ORDER BY height) AS pct FROM h
)
SELECT pct, MIN(height) AS from_cm, MAX(height) AS to_cm, COUNT(*) AS n
FROM t WHERE pct IN (1, 2, 50, 99, 100) GROUP BY pct ORDER BY pct;

-- name: P11 weight percentiles, Source A (one value per athlete)
WITH w AS (
    SELECT DISTINCT id, CAST(weight AS REAL) AS weight FROM stg_a_athlete_events WHERE weight <> 'NA'
), t AS (
    SELECT weight, NTILE(100) OVER (ORDER BY weight) AS pct FROM w
)
SELECT pct, MIN(weight) AS from_kg, MAX(weight) AS to_kg, COUNT(*) AS n
FROM t WHERE pct IN (1, 2, 50, 99, 100) GROUP BY pct ORDER BY pct;

-- name: P12 extreme ages, Source A (age < 12 or > 65)
SELECT CASE WHEN CAST(age AS INTEGER) < 12 THEN 'under 12' ELSE 'over 65' END AS grp,
       sport, COUNT(*) AS n_rows, MIN(CAST(age AS INTEGER)) AS min_age, MAX(CAST(age AS INTEGER)) AS max_age
FROM stg_a_athlete_events
WHERE age <> 'NA' AND (CAST(age AS INTEGER) < 12 OR CAST(age AS INTEGER) > 65)
GROUP BY grp, sport
ORDER BY grp, n_rows DESC;

-- name: P13 youngest and oldest rows, Source A
SELECT * FROM (
    SELECT id, name, sex, age, games, sport, event, medal FROM stg_a_athlete_events
    WHERE age <> 'NA' ORDER BY CAST(age AS INTEGER) ASC LIMIT 3)
UNION ALL
SELECT * FROM (
    SELECT id, name, sex, age, games, sport, event, medal FROM stg_a_athlete_events
    WHERE age <> 'NA' ORDER BY CAST(age AS INTEGER) DESC LIMIT 3);

-- name: P14 extreme height / weight rows, Source A (height < 130 or > 220 cm, weight < 30 or > 180 kg)
SELECT DISTINCT id, name, sex, height, weight, sport
FROM stg_a_athlete_events
WHERE (height <> 'NA' AND (CAST(height AS REAL) < 130 OR CAST(height AS REAL) > 220))
   OR (weight <> 'NA' AND (CAST(weight AS REAL) < 30 OR CAST(weight AS REAL) > 180))
ORDER BY CAST(height AS REAL);

-- name: P15 overall min / max of Height and Weight, Source B
SELECT MIN(CAST(height AS REAL)) AS min_height, MAX(CAST(height AS REAL)) AS max_height,
       MIN(CAST(weight AS REAL)) AS min_weight, MAX(CAST(weight AS REAL)) AS max_weight
FROM stg_b_athlete_bio
WHERE height GLOB '[0-9]*' OR weight GLOB '[0-9]*';

-- name: P16 extreme height / weight rows, Source B
SELECT athlete_id, name, sex, height, weight, country_noc
FROM stg_b_athlete_bio
WHERE (height GLOB '[0-9]*' AND (CAST(height AS REAL) < 130 OR CAST(height AS REAL) > 220))
   OR (weight GLOB '[0-9]*' AND (CAST(weight AS REAL) < 30 OR CAST(weight AS REAL) > 180))
ORDER BY CAST(height AS REAL);

-- ======================================================================
-- 4. Typo / pattern violations (SQLite has no regular expressions: GLOB, LIKE, length)
-- ======================================================================

-- name: P17 pattern violations, Source A
SELECT 'sex not M/F' AS rule, COUNT(*) AS n FROM stg_a_athlete_events WHERE sex NOT IN ('M', 'F')
UNION ALL SELECT 'season not Summer/Winter', COUNT(*) FROM stg_a_athlete_events WHERE season NOT IN ('Summer', 'Winter')
UNION ALL SELECT 'NOC not 3 capital letters', COUNT(*) FROM stg_a_athlete_events WHERE NOT noc GLOB '[A-Z][A-Z][A-Z]'
UNION ALL SELECT 'Games not "YYYY Season"', COUNT(*) FROM stg_a_athlete_events
          WHERE NOT (games GLOB '[0-9][0-9][0-9][0-9] Summer' OR games GLOB '[0-9][0-9][0-9][0-9] Winter')
UNION ALL SELECT 'Games <> Year || Season', COUNT(*) FROM stg_a_athlete_events WHERE games <> year || ' ' || season
UNION ALL SELECT 'medal not Gold/Silver/Bronze/NA', COUNT(*) FROM stg_a_athlete_events
          WHERE medal NOT IN ('Gold', 'Silver', 'Bronze', 'NA')
UNION ALL SELECT 'age not a whole number', COUNT(*) FROM stg_a_athlete_events
          WHERE age <> 'NA' AND (age GLOB '*[^0-9]*' OR age = '')
UNION ALL SELECT 'height not a number', COUNT(*) FROM stg_a_athlete_events
          WHERE height <> 'NA' AND (height GLOB '*[^0-9.]*' OR height = '')
UNION ALL SELECT 'weight not a number', COUNT(*) FROM stg_a_athlete_events
          WHERE weight <> 'NA' AND (weight GLOB '*[^0-9.]*' OR weight = '')
UNION ALL SELECT 'weight with decimals', COUNT(*) FROM stg_a_athlete_events WHERE weight GLOB '*.*'
UNION ALL SELECT 'name with leading/trailing space', COUNT(*) FROM stg_a_athlete_events WHERE name <> trim(name)
UNION ALL SELECT 'name with double space', COUNT(*) FROM stg_a_athlete_events WHERE name LIKE '%  %';

-- name: P18 pattern violations, Source B
SELECT 'bio: sex not Male/Female' AS rule, COUNT(*) AS n FROM stg_b_athlete_bio WHERE sex NOT IN ('Male', 'Female')
UNION ALL SELECT 'bio: NOC not 3 capital letters', COUNT(*) FROM stg_b_athlete_bio
          WHERE country_noc <> '' AND NOT country_noc GLOB '[A-Z][A-Z][A-Z]'
UNION ALL SELECT 'bio: height not a number', COUNT(*) FROM stg_b_athlete_bio
          WHERE height <> '' AND height GLOB '*[^0-9.]*'
UNION ALL SELECT 'bio: weight not a number', COUNT(*) FROM stg_b_athlete_bio
          WHERE weight <> '' AND weight GLOB '*[^0-9.]*'
UNION ALL SELECT 'bio: country with leading/trailing space', COUNT(*) FROM stg_b_athlete_bio WHERE country <> trim(country)
UNION ALL SELECT 'bio: name with leading/trailing space', COUNT(*) FROM stg_b_athlete_bio WHERE name <> trim(name)
UNION ALL SELECT 'bio: name with double space', COUNT(*) FROM stg_b_athlete_bio WHERE name LIKE '%  %'
UNION ALL SELECT 'bio: born = "d Month yyyy"', COUNT(*) FROM stg_b_athlete_bio WHERE born GLOB '[0-9]* [A-Z]* [0-9][0-9][0-9][0-9]'
UNION ALL SELECT 'bio: born = "Month yyyy"', COUNT(*) FROM stg_b_athlete_bio WHERE born GLOB '[A-Z]* [0-9][0-9][0-9][0-9]' AND NOT born LIKE 'in %'
UNION ALL SELECT 'bio: born = "yyyy"', COUNT(*) FROM stg_b_athlete_bio WHERE born GLOB '[0-9][0-9][0-9][0-9]'
UNION ALL SELECT 'bio: born = "(circa yyyy)"', COUNT(*) FROM stg_b_athlete_bio WHERE born GLOB '(circa [0-9][0-9][0-9][0-9])'
UNION ALL SELECT 'bio: born = "(yyyy or yyyy)"', COUNT(*) FROM stg_b_athlete_bio
          WHERE born GLOB '([0-9][0-9][0-9][0-9] or [0-9][0-9][0-9][0-9])'
UNION ALL SELECT 'bio: born holds a place ("in ...")', COUNT(*) FROM stg_b_athlete_bio WHERE born LIKE 'in %'
UNION ALL SELECT 'bio: born other', COUNT(*) FROM stg_b_athlete_bio
          WHERE born <> '' AND NOT (born GLOB '[0-9]* [A-Z]* [0-9][0-9][0-9][0-9]' OR born GLOB '[0-9][0-9][0-9][0-9]'
                OR born GLOB '(circa [0-9][0-9][0-9][0-9])' OR born GLOB '([0-9][0-9][0-9][0-9] or [0-9][0-9][0-9][0-9])'
                OR born LIKE 'in %' OR born GLOB '[A-Z]* [0-9][0-9][0-9][0-9]')
UNION ALL SELECT 'results: medal not Gold/Silver/Bronze/empty', COUNT(*) FROM stg_b_event_results
          WHERE medal NOT IN ('Gold', 'Silver', 'Bronze', '')
UNION ALL SELECT 'results: NOC not 3 capital letters', COUNT(*) FROM stg_b_event_results
          WHERE NOT country_noc GLOB '[A-Z][A-Z][A-Z]'
UNION ALL SELECT 'results: edition not "YYYY Summer/Winter Olympics"', COUNT(*) FROM stg_b_event_results
          WHERE NOT (edition GLOB '[0-9][0-9][0-9][0-9] Summer Olympics' OR edition GLOB '[0-9][0-9][0-9][0-9] Winter Olympics');

-- name: P19 Source B bio values that are not a plain number (height / weight)
SELECT 'height' AS col, height AS value, COUNT(*) AS n FROM stg_b_athlete_bio
WHERE height <> '' AND height GLOB '*[^0-9.]*' GROUP BY height
UNION ALL
SELECT 'weight', weight, COUNT(*) FROM stg_b_athlete_bio
WHERE weight <> '' AND weight GLOB '*[^0-9.]*' GROUP BY weight
ORDER BY n DESC
LIMIT 15;

-- name: P20 Source B editions that are not regular Summer / Winter Games
SELECT edition, COUNT(*) AS n_rows FROM stg_b_event_results
WHERE NOT (edition GLOB '[0-9][0-9][0-9][0-9] Summer Olympics' OR edition GLOB '[0-9][0-9][0-9][0-9] Winter Olympics')
GROUP BY edition;

-- ======================================================================
-- 5. Inconsistent representation
-- ======================================================================

-- name: P21 names with non-ASCII letters (accents etc.)
SELECT 'A' AS src, COUNT(DISTINCT name) AS names_with_non_ascii FROM stg_a_athlete_events WHERE name GLOB '*[^ -~]*'
UNION ALL
SELECT 'B', COUNT(DISTINCT name) FROM stg_b_athlete_bio WHERE name GLOB '*[^ -~]*';

-- name: P22 name format markers: quotes (nicknames), parentheses (maiden names), commas
SELECT 'A' AS src,
       COUNT(DISTINCT id) FILTER (WHERE name LIKE '%"%') AS with_quotes,
       COUNT(DISTINCT id) FILTER (WHERE name LIKE '%(%') AS with_parentheses,
       COUNT(DISTINCT id) FILTER (WHERE name LIKE '%,%') AS with_comma,
       COUNT(DISTINCT id) FILTER (WHERE name LIKE '%•%') AS with_bullet
FROM stg_a_athlete_events
UNION ALL
SELECT 'B',
       COUNT(*) FILTER (WHERE name LIKE '%"%'),
       COUNT(*) FILTER (WHERE name LIKE '%(%'),
       COUNT(*) FILTER (WHERE name LIKE '%,%'),
       COUNT(*) FILTER (WHERE name LIKE '%•%')
FROM stg_b_athlete_bio;

-- name: P23 examples of name formats, Source A
SELECT DISTINCT name FROM stg_a_athlete_events
WHERE name LIKE '%(%' OR name LIKE '%"%'
LIMIT 8;

-- name: P24 examples of name formats, Source B
SELECT name FROM stg_b_athlete_bio
WHERE name LIKE '%(%' OR name LIKE '%•%' OR name LIKE '%"%'
LIMIT 8;

-- name: P25 team names with a numeric suffix ("-1", "-2"), Source A
SELECT COUNT(*) AS n_rows, COUNT(DISTINCT team) AS n_team_names
FROM stg_a_athlete_events
WHERE team GLOB '*-[0-9]' OR team GLOB '*-[0-9][0-9]';

-- name: P26 examples of team suffixes, Source A
SELECT team, COUNT(*) AS n FROM stg_a_athlete_events
WHERE team GLOB '*-[0-9]' OR team GLOB '*-[0-9][0-9]'
GROUP BY team ORDER BY n DESC LIMIT 8;

-- name: P27 the same Games city spelled differently in A and B
SELECT a.games, a.city AS city_a, b.city AS city_b
FROM (SELECT DISTINCT games, year, season, city FROM stg_a_athlete_events) AS a
JOIN stg_b_games AS b ON b.edition = a.year || ' ' || a.season || ' Olympics'
WHERE a.city <> b.city
ORDER BY a.games;

-- name: P28 the same event named differently in A and B (one example sport)
SELECT 'A' AS src, event FROM (SELECT DISTINCT event FROM stg_a_athlete_events WHERE sport = 'Swimming' AND event LIKE '%100 metres Freestyle%')
UNION ALL
SELECT 'B', event FROM (SELECT DISTINCT event FROM stg_b_event_results WHERE sport = 'Swimming' AND event LIKE '100 metres Freestyle%');

-- name: P29 sport names only in one source
SELECT 'only A' AS side, sport FROM (SELECT DISTINCT sport FROM stg_a_athlete_events
                                     EXCEPT SELECT DISTINCT sport FROM stg_b_event_results)
UNION ALL
SELECT 'only B', sport FROM (SELECT DISTINCT sport FROM stg_b_event_results
                             EXCEPT SELECT DISTINCT sport FROM stg_a_athlete_events)
ORDER BY side, sport;

-- ======================================================================
-- 6. Exact duplicates (Lecture 5: "duplicate rows must be treated with caution")
-- ======================================================================

-- name: P30 exact duplicate rows, Source A (all columns except raw_id)
SELECT COUNT(*) AS duplicate_groups, SUM(n) - COUNT(*) AS extra_rows
FROM (SELECT COUNT(*) AS n FROM stg_a_athlete_events
      GROUP BY id, name, sex, age, height, weight, team, noc, games, year, season, city, sport, event, medal
      HAVING COUNT(*) > 1);

-- name: P31 exact duplicate rows by sport, Source A
SELECT sport, COUNT(*) AS duplicate_groups, SUM(n) - COUNT(*) AS extra_rows
FROM (SELECT sport, COUNT(*) AS n FROM stg_a_athlete_events
      GROUP BY id, name, sex, age, height, weight, team, noc, games, year, season, city, sport, event, medal
      HAVING COUNT(*) > 1)
GROUP BY sport
ORDER BY extra_rows DESC;

-- name: P32 exact duplicate rows by Games, Source A (top 8)
SELECT games, SUM(n) - COUNT(*) AS extra_rows
FROM (SELECT games, COUNT(*) AS n FROM stg_a_athlete_events
      GROUP BY id, name, sex, age, height, weight, team, noc, games, year, season, city, sport, event, medal
      HAVING COUNT(*) > 1)
GROUP BY games ORDER BY extra_rows DESC LIMIT 8;

-- name: P33 example of a duplicate group, Source A
SELECT raw_id, id, name, games, sport, event, medal FROM stg_a_athlete_events
WHERE (id, games, event) IN (
    SELECT id, games, event FROM stg_a_athlete_events
    GROUP BY id, name, sex, age, height, weight, team, noc, games, year, season, city, sport, event, medal
    HAVING COUNT(*) > 1 LIMIT 2)
ORDER BY id, raw_id;

-- name: P34 exact duplicate rows, Source B (event results, all columns except raw_id)
SELECT COUNT(*) AS duplicate_groups, SUM(n) - COUNT(*) AS extra_rows
FROM (SELECT COUNT(*) AS n FROM stg_b_event_results
      GROUP BY edition, edition_id, country_noc, sport, event, result_id, athlete, athlete_id, pos, medal, is_team_sport
      HAVING COUNT(*) > 1);

-- name: P35 same athlete twice in the same result, Source B (result_id, athlete_id)
SELECT COUNT(*) AS groups, SUM(n) - COUNT(*) AS extra_rows
FROM (SELECT COUNT(*) AS n FROM stg_b_event_results GROUP BY result_id, athlete_id HAVING COUNT(*) > 1);

-- name: P36 exact duplicate rows, Source B bio (all columns except raw_id)
SELECT COUNT(*) AS duplicate_groups
FROM (SELECT 1 FROM stg_b_athlete_bio
      GROUP BY athlete_id, name, sex, born, height, weight, country, country_noc, description, special_notes
      HAVING COUNT(*) > 1);

-- ======================================================================
-- 7. Constraint violations: keys, functional dependencies, inclusion dependencies (Lecture 7)
-- FD check pattern: GROUP BY lhs HAVING COUNT(DISTINCT rhs) > 1 -> every result row is a violation.
-- ======================================================================

-- name: P37 key ID -> Name, Sex in Source A
SELECT 'ID -> Name' AS fd, COUNT(*) AS violating_ids FROM
    (SELECT id FROM stg_a_athlete_events GROUP BY id HAVING COUNT(DISTINCT name) > 1)
UNION ALL SELECT 'ID -> Sex', COUNT(*) FROM
    (SELECT id FROM stg_a_athlete_events GROUP BY id HAVING COUNT(DISTINCT sex) > 1)
UNION ALL SELECT 'B bio: athlete_id is a key', COUNT(*) FROM
    (SELECT athlete_id FROM stg_b_athlete_bio GROUP BY athlete_id HAVING COUNT(*) > 1);

-- name: P38 FD ID -> Height, Weight in Source A
SELECT 'ID -> Height' AS fd, COUNT(*) AS violating_ids FROM
    (SELECT id FROM stg_a_athlete_events GROUP BY id HAVING COUNT(DISTINCT height) > 1)
UNION ALL SELECT 'ID -> Weight', COUNT(*) FROM
    (SELECT id FROM stg_a_athlete_events GROUP BY id HAVING COUNT(DISTINCT weight) > 1)
UNION ALL SELECT 'ID -> Height, Weight', COUNT(*) FROM
    (SELECT id FROM stg_a_athlete_events GROUP BY id HAVING COUNT(DISTINCT height || '|' || weight) > 1);

-- birth year = Year - Age can differ by 1 for the same athlete (birthday before / after the Games),
-- so only a spread of more than 1 year is a violation
-- name: P39 birth year consistency per athlete, Source A (Year - Age)
SELECT CASE WHEN spread = 0 THEN '0 years' WHEN spread = 1 THEN '1 year (normal)' ELSE '> 1 year (violation)' END AS spread,
       COUNT(*) AS n_athletes
FROM (SELECT id, MAX(CAST(year AS INTEGER) - CAST(age AS INTEGER)) - MIN(CAST(year AS INTEGER) - CAST(age AS INTEGER)) AS spread
      FROM stg_a_athlete_events WHERE age <> 'NA' GROUP BY id)
GROUP BY 1 ORDER BY 1;

-- name: P40 examples of birth-year spread > 1, Source A
SELECT id, name, MIN(CAST(year AS INTEGER) - CAST(age AS INTEGER)) AS min_birth,
       MAX(CAST(year AS INTEGER) - CAST(age AS INTEGER)) AS max_birth, COUNT(*) AS n_rows
FROM stg_a_athlete_events WHERE age <> 'NA'
GROUP BY id
HAVING MAX(CAST(year AS INTEGER) - CAST(age AS INTEGER)) - MIN(CAST(year AS INTEGER) - CAST(age AS INTEGER)) > 1
ORDER BY max_birth - min_birth DESC
LIMIT 8;

-- name: P41 FDs on Games, Event and Team, Source A
SELECT 'Games -> Year, Season' AS fd, COUNT(*) AS violations FROM
    (SELECT games FROM stg_a_athlete_events GROUP BY games HAVING COUNT(DISTINCT year || '|' || season) > 1)
UNION ALL SELECT 'Games -> City', COUNT(*) FROM
    (SELECT games FROM stg_a_athlete_events GROUP BY games HAVING COUNT(DISTINCT city) > 1)
UNION ALL SELECT 'Year, Season -> Games', COUNT(*) FROM
    (SELECT year, season FROM stg_a_athlete_events GROUP BY year, season HAVING COUNT(DISTINCT games) > 1)
UNION ALL SELECT 'Event -> Sport', COUNT(*) FROM
    (SELECT event FROM stg_a_athlete_events GROUP BY event HAVING COUNT(DISTINCT sport) > 1)
UNION ALL SELECT 'Team -> NOC', COUNT(*) FROM
    (SELECT team FROM stg_a_athlete_events GROUP BY team HAVING COUNT(DISTINCT noc) > 1)
UNION ALL SELECT 'NOC -> Team', COUNT(*) FROM
    (SELECT noc FROM stg_a_athlete_events GROUP BY noc HAVING COUNT(DISTINCT team) > 1)
UNION ALL SELECT 'ID, Games -> NOC', COUNT(*) FROM
    (SELECT id, games FROM stg_a_athlete_events GROUP BY id, games HAVING COUNT(DISTINCT noc) > 1)
UNION ALL SELECT 'ID, Games -> Age', COUNT(*) FROM
    (SELECT id, games FROM stg_a_athlete_events GROUP BY id, games HAVING COUNT(DISTINCT age) > 1)
UNION ALL SELECT 'ID -> NOC', COUNT(*) FROM
    (SELECT id FROM stg_a_athlete_events GROUP BY id HAVING COUNT(DISTINCT noc) > 1);

-- name: P42 Games with more than one city, Source A
SELECT games, city, COUNT(*) AS n_rows FROM stg_a_athlete_events
WHERE games IN (SELECT games FROM stg_a_athlete_events GROUP BY games HAVING COUNT(DISTINCT city) > 1)
GROUP BY games, city;

-- name: P43 Team -> NOC violations, Source A (examples)
SELECT team, COUNT(DISTINCT noc) AS n_nocs, GROUP_CONCAT(DISTINCT noc) AS nocs
FROM stg_a_athlete_events GROUP BY team HAVING COUNT(DISTINCT noc) > 1
ORDER BY n_nocs DESC LIMIT 8;

-- name: P44 ID, Games -> Age violations, Source A (examples)
SELECT id, name, games, GROUP_CONCAT(DISTINCT age) AS ages
FROM stg_a_athlete_events GROUP BY id, games HAVING COUNT(DISTINCT age) > 1 LIMIT 5;

-- name: P45 FDs in Source B
SELECT 'results: athlete_id -> athlete name' AS fd, COUNT(*) AS violations FROM
    (SELECT athlete_id FROM stg_b_event_results GROUP BY athlete_id HAVING COUNT(DISTINCT athlete) > 1)
UNION ALL SELECT 'results: result_id -> event', COUNT(*) FROM
    (SELECT result_id FROM stg_b_event_results GROUP BY result_id HAVING COUNT(DISTINCT event) > 1)
UNION ALL SELECT 'results: result_id -> edition', COUNT(*) FROM
    (SELECT result_id FROM stg_b_event_results GROUP BY result_id HAVING COUNT(DISTINCT edition) > 1)
UNION ALL SELECT 'results: edition, sport, event -> result_id', COUNT(*) FROM
    (SELECT edition, sport, event FROM stg_b_event_results GROUP BY edition, sport, event HAVING COUNT(DISTINCT result_id) > 1)
UNION ALL SELECT 'results: athlete name differs from bio name', COUNT(DISTINCT r.athlete_id)
    FROM stg_b_event_results r JOIN stg_b_athlete_bio b ON b.athlete_id = r.athlete_id WHERE r.athlete <> b.name;

-- Inclusion dependencies (Lecture 7): R[X] ⊆ S[Y]. Anti-join with NOT EXISTS lists the violating values.
-- name: P46 inclusion dependencies
SELECT 'A.athlete_events[NOC] ⊆ A.noc_regions[NOC]' AS ind,
       COUNT(DISTINCT e.noc) AS violating_values, COUNT(*) AS violating_rows
FROM stg_a_athlete_events e
WHERE NOT EXISTS (SELECT 1 FROM stg_a_noc_regions r WHERE r.noc = e.noc)
UNION ALL
SELECT 'B.event_results[athlete_id] ⊆ B.athlete_bio[athlete_id]', COUNT(DISTINCT r.athlete_id), COUNT(*)
FROM stg_b_event_results r
WHERE NOT EXISTS (SELECT 1 FROM stg_b_athlete_bio b WHERE b.athlete_id = r.athlete_id)
UNION ALL
SELECT 'B.athlete_bio[athlete_id] ⊆ B.event_results[athlete_id]', COUNT(DISTINCT b.athlete_id), COUNT(*)
FROM stg_b_athlete_bio b
WHERE NOT EXISTS (SELECT 1 FROM stg_b_event_results r WHERE r.athlete_id = b.athlete_id)
UNION ALL
SELECT 'B.event_results[NOC] ⊆ B.country[NOC]', COUNT(DISTINCT r.country_noc), COUNT(*)
FROM stg_b_event_results r
WHERE NOT EXISTS (SELECT 1 FROM stg_b_country c WHERE c.noc = r.country_noc)
UNION ALL
SELECT 'B.event_results[NOC] ⊆ A.noc_regions[NOC]', COUNT(DISTINCT r.country_noc), COUNT(*)
FROM stg_b_event_results r
WHERE NOT EXISTS (SELECT 1 FROM stg_a_noc_regions a WHERE a.noc = r.country_noc)
UNION ALL
SELECT 'B.event_results[edition] ⊆ B.games[edition]', COUNT(DISTINCT r.edition), COUNT(*)
FROM stg_b_event_results r
WHERE NOT EXISTS (SELECT 1 FROM stg_b_games g WHERE g.edition = r.edition);

-- name: P47 NOC codes that break an inclusion dependency (values)
SELECT 'in A events, not in A noc_regions' AS ind, e.noc, COUNT(*) AS n_rows
FROM stg_a_athlete_events e
WHERE NOT EXISTS (SELECT 1 FROM stg_a_noc_regions r WHERE r.noc = e.noc)
GROUP BY e.noc
UNION ALL
SELECT 'in B results, not in A noc_regions', r.country_noc, COUNT(*)
FROM stg_b_event_results r
WHERE NOT EXISTS (SELECT 1 FROM stg_a_noc_regions a WHERE a.noc = r.country_noc)
GROUP BY r.country_noc
UNION ALL
SELECT 'in B results, not in B country', r.country_noc, COUNT(*)
FROM stg_b_event_results r
WHERE NOT EXISTS (SELECT 1 FROM stg_b_country c WHERE c.noc = r.country_noc)
GROUP BY r.country_noc
ORDER BY ind, n_rows DESC;

-- ======================================================================
-- 8. Team-medal inflation
-- A team that wins an event has one row per team member, so counting rows counts one medal per member.
-- ======================================================================

-- name: P48 naive vs one-medal-per-team count, Source A (top 10 NOCs)
SELECT noc,
       COUNT(*) AS naive_medal_rows,
       COUNT(DISTINCT games || '|' || event || '|' || medal) AS medals_one_per_team,
       COUNT(*) - COUNT(DISTINCT games || '|' || event || '|' || medal) AS inflation
FROM stg_a_athlete_events
WHERE medal <> 'NA'
GROUP BY noc
ORDER BY naive_medal_rows DESC
LIMIT 10;

-- name: P49 total inflation, Source A
SELECT COUNT(*) AS naive_medal_rows,
       COUNT(DISTINCT games || '|' || event || '|' || noc || '|' || medal) AS medals_one_per_team
FROM stg_a_athlete_events WHERE medal <> 'NA';

-- ======================================================================
-- 9. Overlap of the two sources
-- ======================================================================

-- name: P50 rows and athletes per Games, A vs B
SELECT a.games, a.n_rows AS rows_a, b.n_rows AS rows_b, a.n_athletes AS athletes_a, b.n_athletes AS athletes_b,
       b.n_athletes - a.n_athletes AS diff_athletes
FROM (SELECT games, COUNT(*) AS n_rows, COUNT(DISTINCT id) AS n_athletes FROM stg_a_athlete_events GROUP BY games) AS a
LEFT JOIN (SELECT substr(edition, 1, 11) AS games, COUNT(*) AS n_rows, COUNT(DISTINCT athlete_id) AS n_athletes
           FROM stg_b_event_results
           WHERE edition GLOB '[0-9][0-9][0-9][0-9] Summer Olympics' OR edition GLOB '[0-9][0-9][0-9][0-9] Winter Olympics'
           GROUP BY edition) AS b
       ON b.games = a.games
ORDER BY a.games;

-- name: P51 Games only in one source
SELECT 'only B' AS side, edition AS games, COUNT(*) AS n_rows FROM stg_b_event_results
WHERE substr(edition, 1, 11) NOT IN (SELECT games FROM stg_a_athlete_events)
GROUP BY edition
UNION ALL
SELECT 'only A', games, COUNT(*) FROM stg_a_athlete_events
WHERE games || ' Olympics' NOT IN (SELECT edition FROM stg_b_event_results)
GROUP BY games;

-- name: P52 total medal rows per source for 1896-2016
SELECT 'A' AS src, medal, COUNT(*) AS n FROM stg_a_athlete_events WHERE medal <> 'NA' GROUP BY medal
UNION ALL
SELECT 'B', medal, COUNT(*) FROM stg_b_event_results
WHERE medal <> '' AND CAST(substr(edition, 1, 4) AS INTEGER) <= 2016
GROUP BY medal
ORDER BY src, medal;

-- ======================================================================
-- 10. Extra checks found while profiling
-- ======================================================================

-- Rule "a Men's event has only male athletes, a Women's event only female athletes".
-- name: P53 athlete sex vs event gender
SELECT 'A' AS src, COUNT(*) FILTER (WHERE sex = 'F' AND event LIKE '% Men''s %') AS female_in_mens,
       COUNT(*) FILTER (WHERE sex = 'M' AND event LIKE '% Women''s %') AS male_in_womens
FROM stg_a_athlete_events
UNION ALL
SELECT 'B', COUNT(*) FILTER (WHERE b.sex = 'Female' AND r.event LIKE '%, Men'),
       COUNT(*) FILTER (WHERE b.sex = 'Male' AND r.event LIKE '%, Women')
FROM stg_b_event_results r JOIN stg_b_athlete_bio b ON b.athlete_id = r.athlete_id;

-- name: P54 the rows that break the sex / event-gender rule, Source B
SELECT r.raw_id, b.athlete_id, b.name, b.sex, r.edition, r.sport, r.event
FROM stg_b_event_results r JOIN stg_b_athlete_bio b ON b.athlete_id = r.athlete_id
WHERE (b.sex = 'Female' AND r.event LIKE '%, Men') OR (b.sex = 'Male' AND r.event LIKE '%, Women')
ORDER BY r.edition;

-- name: P55 athlete name in the results file differs from the bio name, Source B (examples)
SELECT r.athlete_id, b.name AS bio_name, GROUP_CONCAT(DISTINCT r.athlete) AS names_in_results
FROM stg_b_event_results r JOIN stg_b_athlete_bio b ON b.athlete_id = r.athlete_id
WHERE r.athlete <> b.name
GROUP BY r.athlete_id
LIMIT 6;

-- name: P56 same athlete several times in one result with different values, Source B (examples)
SELECT r.raw_id, r.edition, r.event, r.athlete, r.athlete_id, r.pos, r.medal
FROM stg_b_event_results r
JOIN (SELECT result_id, athlete_id FROM stg_b_event_results
      GROUP BY result_id, athlete_id
      HAVING COUNT(*) > 1 AND COUNT(DISTINCT pos || '|' || medal) > 1
      LIMIT 3) AS d
  ON d.result_id = r.result_id AND d.athlete_id = r.athlete_id
ORDER BY r.athlete_id, r.raw_id;

-- name: P57 exact duplicate rows by sport, Source B
SELECT sport, COUNT(*) AS duplicate_groups, SUM(n) - COUNT(*) AS extra_rows
FROM (SELECT sport, COUNT(*) AS n FROM stg_b_event_results
      GROUP BY edition, edition_id, country_noc, sport, event, result_id, athlete, athlete_id, pos, medal, is_team_sport
      HAVING COUNT(*) > 1)
GROUP BY sport
ORDER BY extra_rows DESC;

-- name: P58 Height and Weight missing together, Source B
SELECT COUNT(*) FILTER (WHERE height = '' AND weight = '')   AS both_missing,
       COUNT(*) FILTER (WHERE height = '' AND weight <> '')  AS only_height_missing,
       COUNT(*) FILTER (WHERE height <> '' AND weight = '')  AS only_weight_missing
FROM stg_b_athlete_bio;

-- name: P59 sports that exist only in Source B (rows and first year)
SELECT sport, MIN(substr(edition, 1, 4)) AS first_year, COUNT(*) AS n_rows
FROM stg_b_event_results
WHERE sport NOT IN (SELECT sport FROM stg_a_athlete_events)
GROUP BY sport
ORDER BY n_rows DESC;
