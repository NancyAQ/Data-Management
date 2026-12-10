-- 06_entity_resolution.sql
-- Entity resolution (Lecture 7): the same athlete within a source and across the two sources.
-- Runs before the missing-value imputation (07_missing.sql): when an athlete is found in both sources, a value
-- missing in one source can be taken from the other one, which is better than any imputation.
--
-- Method (the two-step rule of Lecture 7: "use Jaccard (cheap) for pruning, then edit distance to remove false
-- positives"):
--   0. name forms: Source A deleted every non-ASCII letter ('Dueñas' -> 'Dueas'), so A names are compared with
--      the B name written the same way (name_a_style)
--   1. blocking: candidate pairs from the q-gram index (pass 1) or a shared word at the same Games (pass 2)
--   2. step 1 (pruning): Jaccard similarity of the padded 3-gram sets >= 0.25
--   3. step 2 (verification): edit distance per word (a nickname counts as a second form of the first name)
--      + evidence (same Games and event, or same Games and NOC)
--   4. one-to-one: an athlete of one source matches at most one athlete of the other source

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
    nickname TEXT,                  -- the quoted nickname, if it is one ASCII word ('henk' in 'Hendrik "Henk" Kamerbeek')
    PRIMARY KEY (source, athlete_key)
);

INSERT INTO stg_name_norm (source, athlete_key, name)
SELECT DISTINCT 'A', athlete_id, name FROM stg_a_clean;

INSERT INTO stg_name_norm (source, athlete_key, name)
SELECT 'B', athlete_id, name FROM stg_b_bio_clean;

UPDATE stg_name_norm SET name_core = name;

-- keep the nickname: Source B often lists the athlete under it ('Henk Kamerbeek'), so in step 2 it is used as a
-- second form of the first name
UPDATE stg_name_norm
SET nickname = lower(trim(substr(name, instr(name, '"') + 1, instr(substr(name, instr(name, '"') + 1), '"') - 1)))
WHERE name LIKE '%"%"%';
UPDATE stg_name_norm SET nickname = NULL
WHERE nickname = '' OR nickname LIKE '% %' OR nickname GLOB '*[^a-z]*';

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

-- =====================================================================
-- 1. Profiles: one row per athlete and source, with what the matching needs
-- =====================================================================

-- lookups by athlete in the cleaned tables (without these, every per-athlete subquery scans the table)
CREATE INDEX idx_stg_a_clean_athlete ON stg_a_clean (athlete_id, games);
CREATE INDEX idx_stg_b_results_athlete ON stg_b_results_clean (athlete_id, games);

CREATE TABLE stg_athlete_profile (
    source TEXT NOT NULL CHECK (source IN ('A', 'B')),
    athlete_key INTEGER NOT NULL,
    name_match TEXT NOT NULL,      -- A: name_norm; B: name_a_style (same representation as A)
    sex TEXT NOT NULL,
    birth_year INTEGER,            -- A: MIN(year - age) (true year or one less); B: from the bio
    last_year INTEGER,             -- last Games year of the athlete in this source
    PRIMARY KEY (source, athlete_key)
);

INSERT INTO stg_athlete_profile (source, athlete_key, name_match, sex, birth_year, last_year)
SELECT 'A', a.athlete_id, n.name_norm, MIN(a.sex), MIN(a.year - a.age), MAX(a.year)
FROM stg_a_clean a
JOIN stg_name_norm n ON n.source = 'A' AND n.athlete_key = a.athlete_id
GROUP BY a.athlete_id, n.name_norm;

INSERT INTO stg_athlete_profile (source, athlete_key, name_match, sex, birth_year, last_year)
SELECT 'B', b.athlete_id, n.name_a_style, b.sex, b.birth_year,
       (SELECT MAX(r.year) FROM stg_b_results_clean r WHERE r.athlete_id = b.athlete_id)
FROM stg_b_bio_clean b
JOIN stg_name_norm n ON n.source = 'B' AND n.athlete_key = b.athlete_id;

-- participations in a comparable form: the evidence for a match
-- event_key = gender | event name in lower case without accents, '×' written as 'x' ('4 × 100' in B, '4 x 100' in A)
CREATE TABLE stg_er_part (
    source TEXT NOT NULL,
    athlete_key INTEGER NOT NULL,
    games TEXT NOT NULL,
    noc TEXT NOT NULL,
    event_key TEXT NOT NULL
);

INSERT INTO stg_er_part
SELECT DISTINCT 'A', athlete_id, games, noc,
       event_gender || '|' || replace(lower(unaccent(event_name)), '×', 'x')
FROM stg_a_clean;

INSERT INTO stg_er_part
SELECT DISTINCT 'B', athlete_id, games, noc,
       event_gender || '|' || replace(lower(unaccent(event_name)), '×', 'x')
FROM stg_b_results_clean;

CREATE INDEX idx_er_part_event ON stg_er_part (source, athlete_key, games, event_key);
CREATE INDEX idx_er_part_noc ON stg_er_part (source, athlete_key, games, noc);
CREATE INDEX idx_er_part_games_event ON stg_er_part (source, games, event_key);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'ER: A participations whose (Games, event) also exists in B', 'entity resolution: evidence',
       'event names compared after lower case, unaccent and × -> x', COUNT(*)
FROM stg_er_part a
WHERE a.source = 'A'
  AND EXISTS (SELECT 1 FROM stg_er_part b WHERE b.source = 'B' AND b.games = a.games AND b.event_key = a.event_key);

-- =====================================================================
-- 2. q-gram index (Lecture 7: q = 3, with padding '##' ... '$$')
-- stg_name_qgram was created in 03_similarity.sql; the index on gram is built after the table is filled.
-- =====================================================================

INSERT INTO stg_name_qgram (source, athlete_key, gram)
SELECT DISTINCT p.source, p.athlete_key, substr('##' || p.name_match || '$$', num.n, 3)
FROM stg_athlete_profile p
JOIN stg_numbers num ON num.n <= length(p.name_match) + 2;

CREATE INDEX idx_name_qgram_gram ON stg_name_qgram (gram);

-- size of each name's gram set (|s| in the Jaccard formula) and how common each gram is
CREATE TABLE stg_name_ngrams (
    source TEXT NOT NULL, athlete_key INTEGER NOT NULL, n_grams INTEGER NOT NULL,
    PRIMARY KEY (source, athlete_key)
);
INSERT INTO stg_name_ngrams SELECT source, athlete_key, COUNT(*) FROM stg_name_qgram GROUP BY source, athlete_key;

CREATE TABLE stg_qgram_df (gram TEXT PRIMARY KEY, n_names INTEGER NOT NULL);
INSERT INTO stg_qgram_df SELECT gram, COUNT(*) FROM stg_name_qgram GROUP BY gram;

-- statistics for the query planner (sqlite_stat1). Without them SQLite looks up a name's grams through the
-- gram index (thousands of rows for a common gram) instead of the primary key (source, athlete_key, gram),
-- and the Jaccard step below runs for more than 10 minutes instead of seconds.
ANALYZE stg_name_qgram;

-- =====================================================================
-- 3. Blocking, pass 1: the q-gram index
-- Comparing every A name with every B name would be 135,571 x 155,867 = 21 billion pairs. Candidates must
--   * have the same sex and birth years at most 1 apart (blocking), and
--   * share at least 3 "rare" grams: grams that occur in at most 1,500 names. Very common grams ('##j', 'son')
--     would join almost every name with every other name and say little about a match.
-- Only B athletes who took part in 1896-2016 can be in Source A.
-- =====================================================================

CREATE TABLE stg_er_rare_gram (
    source TEXT NOT NULL, athlete_key INTEGER NOT NULL, gram TEXT NOT NULL, sex TEXT NOT NULL, birth_year INTEGER NOT NULL
);

INSERT INTO stg_er_rare_gram
SELECT q.source, q.athlete_key, q.gram, p.sex, p.birth_year
FROM stg_name_qgram q
JOIN stg_qgram_df d ON d.gram = q.gram
JOIN stg_athlete_profile p ON p.source = q.source AND p.athlete_key = q.athlete_key
WHERE d.n_names <= 1500
  AND p.birth_year IS NOT NULL
  AND (p.source = 'A' OR EXISTS (SELECT 1 FROM stg_b_results_clean r WHERE r.athlete_id = p.athlete_key AND r.year <= 2016));

CREATE INDEX idx_er_rare_gram ON stg_er_rare_gram (source, gram, sex, birth_year, athlete_key);

CREATE TABLE stg_er_candidate (
    a_key INTEGER NOT NULL,
    b_key INTEGER NOT NULL,
    pass INTEGER NOT NULL,          -- 1 = q-gram index, 2 = shared word at the same Games
    PRIMARY KEY (a_key, b_key)
);

-- CROSS JOIN keeps this join order in SQLite: each A gram row looks up its B partners in the index
INSERT INTO stg_er_candidate (a_key, b_key, pass)
SELECT a.athlete_key, b.athlete_key, 1
FROM stg_er_rare_gram a
CROSS JOIN stg_er_rare_gram b
    ON b.source = 'B' AND b.gram = a.gram AND b.sex = a.sex AND b.birth_year BETWEEN a.birth_year - 1 AND a.birth_year + 1
WHERE a.source = 'A'
GROUP BY a.athlete_key, b.athlete_key
HAVING COUNT(*) >= 3;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('ER pass 1: candidate pairs from the q-gram index', 'entity resolution: blocking (pruning)',
        'same sex, birth year +-1, >= 3 shared rare 3-grams', changes());

-- =====================================================================
-- 4. Step 1: Jaccard similarity of the full padded 3-gram sets, threshold 0.25
-- (0.3 lost true matches where Source A has a long full name and B a short one: 'lia henrique da silva
-- nicolosi' / 'lia silva' has J = 0.26; the strict step 2 removes the extra false candidates)
-- J(s1, s2) = |s1 ∩ s2| / |s1 ∪ s2| = shared / (|s1| + |s2| - shared)
-- (the same value as the EXCEPT / INTERSECT / UNION version in 03_similarity.sql, computed by counting)
-- CROSS JOIN fixes the join order: without it SQLite loops over all A names x all B names (21 billion pairs)
-- and probes the candidate list last.
-- =====================================================================

CREATE TABLE stg_er_pair (
    a_key INTEGER NOT NULL,
    b_key INTEGER NOT NULL,
    pass INTEGER NOT NULL,
    shared_grams INTEGER NOT NULL,
    jaccard REAL NOT NULL,
    PRIMARY KEY (a_key, b_key)
);

INSERT INTO stg_er_pair (a_key, b_key, pass, shared_grams, jaccard)
SELECT s.a_key, s.b_key, s.pass, s.shared, ROUND(1.0 * s.shared / (na.n_grams + nb.n_grams - s.shared), 4)
FROM (SELECT c.a_key, c.b_key, c.pass, COUNT(*) AS shared
      FROM stg_er_candidate c
      CROSS JOIN stg_name_qgram qa ON qa.source = 'A' AND qa.athlete_key = c.a_key
      CROSS JOIN stg_name_qgram qb ON qb.source = 'B' AND qb.athlete_key = c.b_key AND qb.gram = qa.gram
      WHERE c.pass = 1
      GROUP BY c.a_key, c.b_key, c.pass) AS s
CROSS JOIN stg_name_ngrams na ON na.source = 'A' AND na.athlete_key = s.a_key
CROSS JOIN stg_name_ngrams nb ON nb.source = 'B' AND nb.athlete_key = s.b_key
WHERE 1.0 * s.shared / (na.n_grams + nb.n_grams - s.shared) >= 0.25;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('ER pass 1: pairs with Jaccard >= 0.25', 'entity resolution: Jaccard on 3-grams (pruning)', NULL, changes());

-- =====================================================================
-- 5. Blocking, pass 2: A athletes that got no pair with Jaccard >= 0.25 in pass 1
-- (no birth year in A, or a name made only of common grams such as 'john stark').
-- Candidates: a B athlete of the same sex at the same Games whose name shares a whole word (>= 3 letters).
-- =====================================================================

CREATE TABLE stg_name_token (
    source TEXT NOT NULL, athlete_key INTEGER NOT NULL, pos INTEGER NOT NULL, tok TEXT NOT NULL,
    PRIMARY KEY (source, athlete_key, pos, tok)
);

INSERT INTO stg_name_token (source, athlete_key, pos, tok)
WITH RECURSIVE split(source, athlete_key, rest, pos, tok) AS (
    SELECT source, athlete_key, name_match || ' ', 0, NULL FROM stg_athlete_profile
    UNION ALL
    SELECT source, athlete_key, substr(rest, instr(rest, ' ') + 1), pos + 1, substr(rest, 1, instr(rest, ' ') - 1)
    FROM split WHERE rest <> ''
)
SELECT source, athlete_key, pos, tok FROM split WHERE pos > 0 AND tok <> '';

-- the nickname as a second token at position 1: a word at a position matches if any of its forms matches,
-- so the number of words of a name does not change
INSERT OR IGNORE INTO stg_name_token (source, athlete_key, pos, tok)
SELECT source, athlete_key, 1, nickname FROM stg_name_norm WHERE nickname IS NOT NULL;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('ER: nicknames used as a second form of the first name', 'entity resolution: inconsistent representation',
        'Hendrik "Henk" Kamerbeek (A) / Henk Kamerbeek (B)', changes());

CREATE TABLE stg_er_token_block (
    source TEXT NOT NULL, athlete_key INTEGER NOT NULL, games TEXT NOT NULL, sex TEXT NOT NULL, tok TEXT NOT NULL
);

INSERT INTO stg_er_token_block
SELECT DISTINCT 'A', p.athlete_key, e.games, p.sex, t.tok
FROM stg_athlete_profile p
JOIN stg_er_part e ON e.source = 'A' AND e.athlete_key = p.athlete_key
JOIN stg_name_token t ON t.source = 'A' AND t.athlete_key = p.athlete_key
WHERE p.source = 'A' AND length(t.tok) >= 3
  AND NOT EXISTS (SELECT 1 FROM stg_er_pair x WHERE x.a_key = p.athlete_key);

INSERT INTO stg_er_token_block
SELECT DISTINCT 'B', p.athlete_key, e.games, p.sex, t.tok
FROM stg_athlete_profile p
JOIN stg_er_part e ON e.source = 'B' AND e.athlete_key = p.athlete_key
JOIN stg_name_token t ON t.source = 'B' AND t.athlete_key = p.athlete_key
WHERE p.source = 'B' AND length(t.tok) >= 3 AND CAST(substr(e.games, 1, 4) AS INTEGER) <= 2016;

CREATE INDEX idx_er_token_block ON stg_er_token_block (source, games, sex, tok, athlete_key);

INSERT INTO stg_er_candidate (a_key, b_key, pass)
SELECT DISTINCT a.athlete_key, b.athlete_key, 2
FROM stg_er_token_block a
CROSS JOIN stg_er_token_block b
    ON b.source = 'B' AND b.games = a.games AND b.sex = a.sex AND b.tok = a.tok
WHERE a.source = 'A'
  AND NOT EXISTS (SELECT 1 FROM stg_er_candidate c WHERE c.a_key = a.athlete_key AND c.b_key = b.athlete_key);
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('ER pass 2: candidate pairs from a shared word at the same Games', 'entity resolution: blocking',
        'for A athletes without a pass-1 pair', changes());

INSERT INTO stg_er_pair (a_key, b_key, pass, shared_grams, jaccard)
SELECT s.a_key, s.b_key, s.pass, s.shared, ROUND(1.0 * s.shared / (na.n_grams + nb.n_grams - s.shared), 4)
FROM (SELECT c.a_key, c.b_key, c.pass, COUNT(*) AS shared
      FROM stg_er_candidate c
      CROSS JOIN stg_name_qgram qa ON qa.source = 'A' AND qa.athlete_key = c.a_key
      CROSS JOIN stg_name_qgram qb ON qb.source = 'B' AND qb.athlete_key = c.b_key AND qb.gram = qa.gram
      WHERE c.pass = 2
      GROUP BY c.a_key, c.b_key, c.pass) AS s
CROSS JOIN stg_name_ngrams na ON na.source = 'A' AND na.athlete_key = s.a_key
CROSS JOIN stg_name_ngrams nb ON nb.source = 'B' AND nb.athlete_key = s.b_key
WHERE 1.0 * s.shared / (na.n_grams + nb.n_grams - s.shared) >= 0.25;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('ER pass 2: pairs with Jaccard >= 0.25', 'entity resolution: Jaccard on 3-grams (pruning)', NULL, changes());

-- =====================================================================
-- 6. Step 2: verification with edit distance per word, plus evidence
-- Source A has full names ('franco giacomo giulio maria pivoli'), Source B short ones ('franco pivoli'), so the
-- edit distance of the whole names is large even for true matches. Instead every word of the shorter name must
-- match a word of the longer name:
--   words of <= 3 letters: equal; 4-7 letters: levenshtein <= 1; 8 or more: levenshtein <= 2;
--   the first words may also be a prefix of each other ('al' / 'albert', 'herb' / 'herbert');
--   and the matched words of the longer name must be different words (no word used twice).
-- The extra words of the longer name cost nothing (like a gap with cost 0 in Needleman-Wunsch).
-- =====================================================================

CREATE TABLE stg_er_word_match (
    a_key INTEGER NOT NULL, b_key INTEGER NOT NULL, a_pos INTEGER NOT NULL, b_pos INTEGER NOT NULL,
    a_tok TEXT NOT NULL, b_tok TEXT NOT NULL, dist INTEGER NOT NULL, ok INTEGER NOT NULL
);

-- the distance is stored first and the flag computed afterwards: written as one query, SQLite merges the subquery
-- into the outer query and calls levenshtein() twice per word pair
INSERT INTO stg_er_word_match (a_key, b_key, a_pos, b_pos, a_tok, b_tok, dist, ok)
SELECT p.a_key, p.b_key, ta.pos, tb.pos, ta.tok, tb.tok, levenshtein(ta.tok, tb.tok), 0
FROM stg_er_pair p
CROSS JOIN stg_name_token ta ON ta.source = 'A' AND ta.athlete_key = p.a_key
CROSS JOIN stg_name_token tb ON tb.source = 'B' AND tb.athlete_key = p.b_key;

UPDATE stg_er_word_match
SET ok = dist <= CASE WHEN MIN(length(a_tok), length(b_tok)) >= 8 THEN 2
                      WHEN MIN(length(a_tok), length(b_tok)) >= 4 THEN 1
                      ELSE 0 END
         OR (a_pos = 1 AND b_pos = 1 AND MIN(length(a_tok), length(b_tok)) >= 2
             AND (b_tok LIKE a_tok || '%' OR a_tok LIKE b_tok || '%'));

CREATE INDEX idx_er_word_match ON stg_er_word_match (a_key, b_key);

CREATE TABLE stg_athlete_match (
    a_id INTEGER NOT NULL,
    b_id INTEGER NOT NULL,
    pass INTEGER NOT NULL,
    jaccard REAL NOT NULL,
    edit_distance INTEGER,       -- levenshtein of the whole names (for the report; not used in the decision)
    words_short INTEGER,         -- words in the shorter name
    words_matched INTEGER,       -- of these, how many match a word of the longer name
    words_used_long INTEGER,     -- how many different words of the longer name are matched
    word_distance INTEGER,       -- sum of the best edit distances of the matched words
    ev_event INTEGER,            -- share a (Games, event)
    ev_games_noc INTEGER,        -- share a (Games, NOC)
    birth_ok INTEGER,            -- birth years at most 1 apart, or one of them unknown
    decision TEXT,               -- match / conflict / review / rejected
    PRIMARY KEY (a_id, b_id)
);

INSERT INTO stg_athlete_match (a_id, b_id, pass, jaccard, words_short, words_matched, words_used_long, word_distance)
SELECT p.a_key, p.b_key, p.pass, p.jaccard,
       CASE WHEN wa.n_words <= wb.n_words THEN wa.n_words ELSE wb.n_words END,
       CASE WHEN wa.n_words <= wb.n_words THEN wa.n_ok ELSE wb.n_ok END,
       CASE WHEN wa.n_words <= wb.n_words THEN wb.n_ok ELSE wa.n_ok END,
       CASE WHEN wa.n_words <= wb.n_words THEN wa.dist ELSE wb.dist END
FROM stg_er_pair p
JOIN (SELECT a_key, b_key, COUNT(*) AS n_words, SUM(best_ok) AS n_ok, SUM(best_dist) AS dist
      FROM (SELECT a_key, b_key, a_pos, MAX(ok) AS best_ok, MIN(dist) AS best_dist
            FROM stg_er_word_match GROUP BY a_key, b_key, a_pos)
      GROUP BY a_key, b_key) AS wa ON wa.a_key = p.a_key AND wa.b_key = p.b_key
JOIN (SELECT a_key, b_key, COUNT(*) AS n_words, SUM(best_ok) AS n_ok, SUM(best_dist) AS dist
      FROM (SELECT a_key, b_key, b_pos, MAX(ok) AS best_ok, MIN(dist) AS best_dist
            FROM stg_er_word_match GROUP BY a_key, b_key, b_pos)
      GROUP BY a_key, b_key) AS wb ON wb.a_key = p.a_key AND wb.b_key = p.b_key;

UPDATE stg_athlete_match
SET ev_event = EXISTS (SELECT 1 FROM stg_er_part pa
                       JOIN stg_er_part pb ON pb.source = 'B' AND pb.athlete_key = b_id
                                          AND pb.games = pa.games AND pb.event_key = pa.event_key
                       WHERE pa.source = 'A' AND pa.athlete_key = a_id),
    ev_games_noc = EXISTS (SELECT 1 FROM stg_er_part pa
                           JOIN stg_er_part pb ON pb.source = 'B' AND pb.athlete_key = b_id
                                              AND pb.games = pa.games AND pb.noc = pa.noc
                           WHERE pa.source = 'A' AND pa.athlete_key = a_id),
    birth_ok = (SELECT pa.birth_year IS NULL OR pb.birth_year IS NULL OR abs(pa.birth_year - pb.birth_year) <= 1
                FROM stg_athlete_profile pa, stg_athlete_profile pb
                WHERE pa.source = 'A' AND pa.athlete_key = a_id AND pb.source = 'B' AND pb.athlete_key = b_id);

-- decision before the one-to-one rule
UPDATE stg_athlete_match
SET decision = CASE
        -- a one-word name ('menault', 'roseli': early athletes listed by surname, players known by one name)
        -- is weak evidence on its own, so it also needs a shared event
        -- every word of the shorter name matched, by as many different words of the longer name
        -- ('wang fang' / 'wang ling': 'fang' is one edit from 'wang', but 'wang' is already used)
        WHEN words_matched = words_short AND words_used_long >= words_short
             AND words_short = 1 AND ev_event AND birth_ok THEN 'match'
        WHEN words_matched = words_short AND words_used_long >= words_short
             AND words_short >= 2 AND (ev_event OR ev_games_noc) AND birth_ok THEN 'match'
        -- birth years more than 1 apart, but the whole name matches and both share an event AND the NOC at the same
        -- Games: one source has a wrong age / birth date (Gustav Casmir: 1875 in A, 1872 in B). Two different
        -- people with the same name in the same event for the same country is far less likely than a wrong age.
        -- The birth-year difference is counted in the integration step.
        WHEN words_matched = words_short AND words_used_long >= words_short
             AND words_short >= 2 AND ev_event AND ev_games_noc AND NOT birth_ok THEN 'match'
        -- near misses: same event, similar name, but a word does not match
        WHEN jaccard >= 0.5 AND ev_event AND birth_ok THEN 'review'
        ELSE 'rejected' END;

-- edit distance of the whole names, for the report (shows why it is not used for the decision);
-- only for the pairs that were not rejected, because levenshtein() on long names is slow
UPDATE stg_athlete_match
SET edit_distance = levenshtein((SELECT name_match FROM stg_athlete_profile WHERE source = 'A' AND athlete_key = a_id),
                                (SELECT name_match FROM stg_athlete_profile WHERE source = 'B' AND athlete_key = b_id))
WHERE decision <> 'rejected';

-- =====================================================================
-- 7. One-to-one: each athlete matches at most one athlete of the other source.
-- If several pairs of one athlete pass, the pair that is best for BOTH athletes is kept (shared event first,
-- then higher Jaccard, then smaller word distance); the other pairs become 'conflict' and go to manual review.
-- =====================================================================

CREATE TABLE stg_tmp_rank AS
SELECT a_id, b_id,
       ROW_NUMBER() OVER (PARTITION BY a_id ORDER BY ev_event DESC, birth_ok DESC, jaccard DESC, word_distance, b_id) AS rank_for_a,
       ROW_NUMBER() OVER (PARTITION BY b_id ORDER BY ev_event DESC, birth_ok DESC, jaccard DESC, word_distance, a_id) AS rank_for_b
FROM stg_athlete_match WHERE decision = 'match';
CREATE INDEX idx_tmp_rank ON stg_tmp_rank (a_id, b_id);
CREATE INDEX idx_athlete_match_b ON stg_athlete_match (b_id, decision);
CREATE INDEX idx_athlete_match_decision ON stg_athlete_match (decision);

UPDATE stg_athlete_match SET decision = 'conflict'
WHERE decision = 'match'
  AND EXISTS (SELECT 1 FROM stg_tmp_rank r
              WHERE r.a_id = stg_athlete_match.a_id AND r.b_id = stg_athlete_match.b_id
                AND (r.rank_for_a > 1 OR r.rank_for_b > 1));
DROP TABLE stg_tmp_rank;

-- a review pair for an athlete that already has a match elsewhere is not interesting any more
UPDATE stg_athlete_match SET decision = 'rejected'
WHERE decision = 'review'
  AND (EXISTS (SELECT 1 FROM stg_athlete_match m WHERE m.a_id = stg_athlete_match.a_id AND m.decision = 'match')
       OR EXISTS (SELECT 1 FROM stg_athlete_match m WHERE m.b_id = stg_athlete_match.b_id AND m.decision = 'match'));

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'ER: pairs decided "' || decision || '"', 'entity resolution: edit distance verification + one-to-one',
       'pass 1: ' || SUM(pass = 1) || ', pass 2: ' || SUM(pass = 2), COUNT(*)
FROM stg_athlete_match GROUP BY decision;


-- =====================================================================
-- 8. Duplicates within Source A
-- Two A ids that both pass the verification against the SAME B athlete may be one person that Source A split in
-- two. Most such pairs are different people, though: teammates with similar names at the same Games (two
-- 'kim yeong hui' in one team). So a pair is only a candidate when
--   * the two A ids never took part in the same Games, and
--   * their names also pass the word rule against each other.
-- Even then it is not merged automatically: e.g. 'rhona wurtele' / 'rhoda wurtele eaves' pass every test but
-- Rhona and Rhoda Wurtele are twin sisters. The candidates go to manual review (app: review and merge).
-- =====================================================================

CREATE TABLE stg_er_within_source (
    source TEXT NOT NULL,
    key1 INTEGER NOT NULL,
    key2 INTEGER NOT NULL,
    via_key INTEGER NOT NULL,     -- the athlete of the other source both ids matched
    decision TEXT NOT NULL DEFAULT 'review',
    PRIMARY KEY (source, key1, key2)
);

CREATE TABLE stg_tmp_within AS
SELECT m1.a_id AS key1, m2.a_id AS key2, m1.b_id AS via_key
FROM stg_athlete_match m1
JOIN stg_athlete_match m2 ON m2.b_id = m1.b_id AND m2.a_id > m1.a_id AND m2.decision IN ('match', 'conflict')
WHERE m1.decision IN ('match', 'conflict')
  AND NOT EXISTS (SELECT 1 FROM stg_er_part x
                  JOIN stg_er_part y ON y.source = 'A' AND y.athlete_key = m2.a_id AND y.games = x.games
                  WHERE x.source = 'A' AND x.athlete_key = m1.a_id);

-- word rule between the two A names (same thresholds as in step 2)
CREATE TABLE stg_tmp_within_words AS
SELECT w.key1, w.key2, t1.pos AS pos1, t2.pos AS pos2,
       (levenshtein(t1.tok, t2.tok) <= CASE WHEN MIN(length(t1.tok), length(t2.tok)) >= 8 THEN 2
                                            WHEN MIN(length(t1.tok), length(t2.tok)) >= 4 THEN 1 ELSE 0 END
        OR (t1.pos = 1 AND t2.pos = 1 AND MIN(length(t1.tok), length(t2.tok)) >= 2
            AND (t2.tok LIKE t1.tok || '%' OR t1.tok LIKE t2.tok || '%'))) AS ok
FROM stg_tmp_within w
CROSS JOIN stg_name_token t1 ON t1.source = 'A' AND t1.athlete_key = w.key1
CROSS JOIN stg_name_token t2 ON t2.source = 'A' AND t2.athlete_key = w.key2;

INSERT INTO stg_er_within_source (source, key1, key2, via_key)
SELECT 'A', w.key1, w.key2, w.via_key
FROM stg_tmp_within w
JOIN (SELECT key1, key2,
             COUNT(DISTINCT pos1) AS n1, COUNT(DISTINCT CASE WHEN ok THEN pos1 END) AS ok1,
             COUNT(DISTINCT pos2) AS n2, COUNT(DISTINCT CASE WHEN ok THEN pos2 END) AS ok2
      FROM stg_tmp_within_words GROUP BY key1, key2) AS c ON c.key1 = w.key1 AND c.key2 = w.key2
WHERE MIN(c.ok1, c.ok2) >= MIN(c.n1, c.n2);

DROP TABLE stg_tmp_within;
DROP TABLE stg_tmp_within_words;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('ER: possible duplicates within Source A (for review)', 'entity resolution: duplicates within a source',
        'two A ids, never at the same Games, both matching one B athlete', changes());

-- =====================================================================
-- 9. Integration: one row per real person
--   matched pairs -> one person with both source ids
--   unmatched athletes of either source are kept (not dropped)
-- Values: the Source B name is the canonical name (it keeps the accents that Source A deleted); B's birth year
-- is exact, A's is estimated from the age (year - age, can be one year too high). For height and weight a value
-- missing in one source is taken from the other source; if both sources have a value and they differ, Source B
-- (Olympedia, the newer and maintained source) is used, and the conflict is counted.
-- =====================================================================

CREATE TABLE stg_person (
    person_id INTEGER PRIMARY KEY,
    a_id INTEGER UNIQUE,
    b_id INTEGER UNIQUE,
    name TEXT NOT NULL,
    sex TEXT NOT NULL,
    birth_year INTEGER,
    birth_year_source TEXT,     -- 'B' (from the birth date) or 'A (from age)'
    height REAL,
    height_source TEXT,
    weight REAL,
    weight_source TEXT
);

-- per-athlete values of Source A (height and weight are the same in every row of an athlete: FD ID -> Height, Weight)
CREATE TABLE stg_tmp_a_athlete AS
SELECT athlete_id, MIN(name) AS name, MIN(sex) AS sex, MIN(year - age) AS birth_year,
       MIN(height) AS height, MIN(weight) AS weight
FROM stg_a_clean GROUP BY athlete_id;
CREATE UNIQUE INDEX idx_tmp_a_athlete ON stg_tmp_a_athlete (athlete_id);

INSERT INTO stg_person (a_id, b_id, name, sex, birth_year, birth_year_source, height, height_source, weight, weight_source)
SELECT a.athlete_id, b.athlete_id, b.name, b.sex,
       COALESCE(b.birth_year, a.birth_year),
       CASE WHEN b.birth_year IS NOT NULL THEN 'B' WHEN a.birth_year IS NOT NULL THEN 'A (from age)' END,
       COALESCE(b.height, a.height),
       CASE WHEN b.height IS NOT NULL THEN 'B' WHEN a.height IS NOT NULL THEN 'A' END,
       COALESCE(b.weight, a.weight),
       CASE WHEN b.weight IS NOT NULL THEN 'B' WHEN a.weight IS NOT NULL THEN 'A' END
FROM stg_athlete_match m
JOIN stg_tmp_a_athlete a ON a.athlete_id = m.a_id
JOIN stg_b_bio_clean b ON b.athlete_id = m.b_id
WHERE m.decision = 'match';
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('integration: persons found in both sources', 'data integration', NULL, changes());

INSERT INTO stg_person (a_id, b_id, name, sex, birth_year, birth_year_source, height, height_source, weight, weight_source)
SELECT a.athlete_id, NULL, a.name, a.sex, a.birth_year, CASE WHEN a.birth_year IS NOT NULL THEN 'A (from age)' END,
       a.height, CASE WHEN a.height IS NOT NULL THEN 'A' END,
       a.weight, CASE WHEN a.weight IS NOT NULL THEN 'A' END
FROM stg_tmp_a_athlete a
WHERE NOT EXISTS (SELECT 1 FROM stg_athlete_match m WHERE m.a_id = a.athlete_id AND m.decision = 'match');
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('integration: persons only in Source A', 'data integration', 'kept, not dropped', changes());

INSERT INTO stg_person (a_id, b_id, name, sex, birth_year, birth_year_source, height, height_source, weight, weight_source)
SELECT NULL, b.athlete_id, b.name, b.sex, b.birth_year, CASE WHEN b.birth_year IS NOT NULL THEN 'B' END,
       b.height, CASE WHEN b.height IS NOT NULL THEN 'B' END,
       b.weight, CASE WHEN b.weight IS NOT NULL THEN 'B' END
FROM stg_b_bio_clean b
WHERE NOT EXISTS (SELECT 1 FROM stg_athlete_match m WHERE m.b_id = b.athlete_id AND m.decision = 'match');
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
VALUES ('integration: persons only in Source B', 'data integration',
        'incl. athletes of 2018-2022 and of events Source A does not have', changes());

-- what the second source added, and where the two sources disagree (matched persons only)
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'integration: height missing in A, filled from B', 'missing values: filled from the other source', NULL, COUNT(*)
FROM stg_person p JOIN stg_tmp_a_athlete a ON a.athlete_id = p.a_id
WHERE p.b_id IS NOT NULL AND a.height IS NULL AND p.height IS NOT NULL;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'integration: weight missing in A, filled from B', 'missing values: filled from the other source', NULL, COUNT(*)
FROM stg_person p JOIN stg_tmp_a_athlete a ON a.athlete_id = p.a_id
WHERE p.b_id IS NOT NULL AND a.weight IS NULL AND p.weight IS NOT NULL;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'integration: height missing in B, filled from A', 'missing values: filled from the other source', NULL, COUNT(*)
FROM stg_person p WHERE p.b_id IS NOT NULL AND p.a_id IS NOT NULL AND p.height_source = 'A';

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'integration: weight missing in B, filled from A', 'missing values: filled from the other source', NULL, COUNT(*)
FROM stg_person p WHERE p.b_id IS NOT NULL AND p.a_id IS NOT NULL AND p.weight_source = 'A';

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'integration: height differs between A and B (B used)', 'inconsistency between sources', NULL, COUNT(*)
FROM stg_person p JOIN stg_tmp_a_athlete a ON a.athlete_id = p.a_id JOIN stg_b_bio_clean b ON b.athlete_id = p.b_id
WHERE a.height IS NOT NULL AND b.height IS NOT NULL AND a.height <> b.height;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'integration: weight differs between A and B (B used)', 'inconsistency between sources', NULL, COUNT(*)
FROM stg_person p JOIN stg_tmp_a_athlete a ON a.athlete_id = p.a_id JOIN stg_b_bio_clean b ON b.athlete_id = p.b_id
WHERE a.weight IS NOT NULL AND b.weight IS NOT NULL AND a.weight <> b.weight;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'integration: birth year A (from age) differs from B by more than 1', 'inconsistency between sources', NULL, COUNT(*)
FROM stg_person p JOIN stg_tmp_a_athlete a ON a.athlete_id = p.a_id JOIN stg_b_bio_clean b ON b.athlete_id = p.b_id
WHERE abs(a.birth_year - b.birth_year) > 1;

-- do the two sources describe the same participations? (matched persons, Games 1896-2016)
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'integration: A participations of matched persons', 'data integration', NULL, COUNT(*)
FROM stg_er_part pa JOIN stg_person p ON p.a_id = pa.athlete_key AND p.b_id IS NOT NULL
WHERE pa.source = 'A';

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'integration: ... of these also in B (same person, Games and event)', 'data integration', NULL, COUNT(*)
FROM stg_er_part pa JOIN stg_person p ON p.a_id = pa.athlete_key AND p.b_id IS NOT NULL
WHERE pa.source = 'A'
  AND EXISTS (SELECT 1 FROM stg_er_part pb WHERE pb.source = 'B' AND pb.athlete_key = p.b_id
                                              AND pb.games = pa.games AND pb.event_key = pa.event_key);

DROP TABLE stg_tmp_a_athlete;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: a source id used by more than one person', 'key (expected 0)', NULL, COUNT(*)
FROM (SELECT a_id FROM stg_person WHERE a_id IS NOT NULL GROUP BY a_id HAVING COUNT(*) > 1
      UNION ALL
      SELECT b_id FROM stg_person WHERE b_id IS NOT NULL GROUP BY b_id HAVING COUNT(*) > 1);
