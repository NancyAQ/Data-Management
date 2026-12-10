-- constraint_demo.sql
-- Shows that the constraints of 08_schema.sql work on the real data: every change below breaks a rule and must be
-- rejected by the database. Run with:  python src/run_sql.py sql/queries/constraint_demo.sql
-- (Lecture 4: keys, foreign keys, attribute- and tuple-level CHECK, triggers instead of assertions)
-- Everything runs in one transaction that is rolled back at the end, so the database does not change.

BEGIN;

-- name: key: the same athlete twice in the same event at the same Games
-- expect: error
INSERT INTO participation (athlete_id, games_id, event_id, noc, team_name, medal, source, source_row_id)
SELECT athlete_id, games_id, event_id, noc, team_name, medal, source, source_row_id
FROM participation WHERE participation_id = (SELECT MIN(participation_id) FROM participation);

-- name: attribute CHECK: a medal that does not exist
-- expect: error
UPDATE participation SET medal = 'Platinum'
WHERE participation_id = (SELECT MIN(participation_id) FROM participation);

-- name: foreign key: a NOC that is not in the country table
-- expect: error
UPDATE participation SET noc = 'XYZ'
WHERE participation_id = (SELECT MIN(participation_id) FROM participation);

-- name: foreign key (composite): an event that was not held at that Games
-- (a participation is moved to another Games the same athlete attended, so the FK to athlete_games
--  still holds, but where that event did not take place, so the FK to games_event fails)
-- expect: error
UPDATE participation
SET games_id = (SELECT MIN(ag.games_id) FROM athlete_games ag
                WHERE ag.athlete_id = participation.athlete_id
                  AND NOT EXISTS (SELECT 1 FROM games_event ge
                                  WHERE ge.games_id = ag.games_id AND ge.event_id = participation.event_id))
WHERE participation_id = (SELECT MIN(p.participation_id) FROM participation p
                          JOIN athlete_games ag ON ag.athlete_id = p.athlete_id
                          WHERE NOT EXISTS (SELECT 1 FROM games_event ge
                                            WHERE ge.games_id = ag.games_id AND ge.event_id = p.event_id));

-- name: foreign key, default policy (reject): deleting an athlete who has participations
-- expect: error
DELETE FROM athlete WHERE athlete_id = (SELECT MIN(athlete_id) FROM participation);

-- name: STRICT table: a text in an INTEGER column
-- expect: error
UPDATE athlete SET birth_year = 'nineteen-twenty' WHERE athlete_id = (SELECT MIN(athlete_id) FROM athlete);

-- name: tuple-level CHECK: BMI below 12 (183 cm, 28 kg, the Zerhusen error of Source A)
-- expect: error
UPDATE athlete SET height_cm = 183, height_source = 'A', weight_kg = 28, weight_source = 'A'
WHERE athlete_id = (SELECT MIN(athlete_id) FROM athlete);

-- name: tuple-level CHECK: a value without its source
-- expect: error
UPDATE athlete SET height_source = NULL
WHERE athlete_id = (SELECT MIN(athlete_id) FROM athlete WHERE height_cm IS NOT NULL);

-- name: trigger: a woman in a men's event (not a rowing coxswain)
-- expect: error
UPDATE participation
SET event_id = (SELECT e.event_id FROM event e JOIN sport s ON s.sport_id = e.sport_id
                WHERE s.name = 'Athletics' AND e.gender = 'M' AND e.name = '100 metres')
WHERE participation_id = (SELECT MIN(p.participation_id) FROM participation p
                          JOIN athlete a ON a.athlete_id = p.athlete_id WHERE a.sex = 'F');

-- name: trigger: changing the sex of a man who took part in men's events
-- expect: error
UPDATE athlete SET sex = 'F'
WHERE athlete_id = (SELECT MIN(p.athlete_id) FROM participation p
                    JOIN event e ON e.event_id = p.event_id JOIN sport s ON s.sport_id = e.sport_id
                    WHERE e.gender = 'M' AND s.name <> 'Rowing');

-- name: trigger: an imputed value for a value that is known
-- expect: error
INSERT INTO athlete_imputed (athlete_id, attribute, value, method)
SELECT MIN(athlete_id), 'height_cm', 170, 'demo' FROM athlete WHERE height_cm IS NOT NULL;

-- name: trigger: an alias that is still an athlete's own source id
-- expect: error
INSERT INTO athlete_alias (athlete_id, source, source_id, method)
SELECT athlete_id, 'A', source_a_id, 'demo' FROM athlete WHERE source_a_id IS NOT NULL LIMIT 1;

-- name: allowed: a woman coxing a men's eight (the exception of the trigger), checked without changing anything
SELECT a.name, a.sex, s.name AS sport, e.name AS event, e.gender, g.year
FROM participation p
JOIN athlete a ON a.athlete_id = p.athlete_id
JOIN event e ON e.event_id = p.event_id
JOIN sport s ON s.sport_id = e.sport_id
JOIN games g ON g.games_id = p.games_id
WHERE (e.gender = 'M' AND a.sex = 'F') OR (e.gender = 'W' AND a.sex = 'M');

ROLLBACK;
