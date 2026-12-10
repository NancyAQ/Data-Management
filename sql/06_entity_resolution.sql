-- 07_entity_resolution.sql
-- Entity resolution (Lecture 7): the same athlete within a source and across the two sources.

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

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: normalized names with non-ASCII letters left', 'inconsistent representation (expected 0)', NULL, COUNT(*)
FROM stg_name_norm WHERE name_norm GLOB '*[^ -~]*';
