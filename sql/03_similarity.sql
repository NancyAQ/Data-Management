-- 03_similarity.sql
-- The similarity / distance measures of Lecture 7 (entity resolution), written in SQL so that the
-- method in the report is exactly the one from class:
--   * q-grams with q = 3, with and without padding ('##' || s || '$$')
--   * set difference  H(s1, s2) = |s1 - s2| + |s2 - s1|      (EXCEPT)
--   * Jaccard         J(s1, s2) = |s1 ∩ s2| / |s1 ∪ s2|       (INTERSECT, UNION)
--   * Levenshtein edit distance: levenshtein(a, b), registered in src/db.py (same DP as in the lecture)
-- SQL views cannot take parameters, so the strings to compare are stored in a small table.

-- ---------------------------------------------------------------------
-- Pairs of strings to compare: the lecture examples + examples from our data
-- ---------------------------------------------------------------------
CREATE TABLE stg_sim_pairs (
    pair_id INTEGER PRIMARY KEY,
    s1 TEXT NOT NULL,
    s2 TEXT NOT NULL,
    note TEXT
);

INSERT INTO stg_sim_pairs (s1, s2, note) VALUES
    ('washington', 'woshington', 'Lecture 7 example (q-grams, H, Jaccard)'),
    ('William Cohen', 'Willliam Cohon', 'Lecture 7 example (edit distance)'),
    ('MCCOHN', 'COHEN', 'Lecture 7 example (edit distance)'),
    -- from our data: Source A deletes accented letters, Source B keeps them
    ('roberto dueas', 'roberto duenas', 'A vs B (accent deleted in A)'),
    ('marek galiski', 'marek galinski', 'A vs B (accent deleted in A)'),
    ('arvydas romas sabonis', 'arvydas sabonis', 'A vs B (middle name only in A)'),
    -- a different person with a similar name
    ('anna smith', 'hanna schmidt', 'different people');

-- ---------------------------------------------------------------------
-- q-grams (q = 3) of every string in stg_sim_pairs, stored as a SET (DISTINCT)
-- substr(s, n, 3) for n = 1 .. length(s) - 2, using the numbers table from 00_setup.sql
-- ---------------------------------------------------------------------
CREATE VIEW v_sim_strings AS
SELECT s1 AS s FROM stg_sim_pairs
UNION
SELECT s2 FROM stg_sim_pairs;

CREATE VIEW v_qgram3 AS
SELECT DISTINCT str.s, substr(str.s, num.n, 3) AS gram
FROM v_sim_strings AS str
JOIN stg_numbers AS num ON num.n <= length(str.s) - 2;

-- the lecture's variation with padding: '##' at the start and '$$' at the end, so the first and last
-- letters also appear in 3 grams each
CREATE VIEW v_qgram3_padded AS
SELECT DISTINCT str.s, substr('##' || str.s || '$$', num.n, 3) AS gram
FROM v_sim_strings AS str
JOIN stg_numbers AS num ON num.n <= length(str.s) + 2;

-- ---------------------------------------------------------------------
-- H, Jaccard and edit distance for every pair, written with the set operations from Lecture 2
-- ---------------------------------------------------------------------
CREATE VIEW v_sim_pair AS
SELECT p.pair_id, p.s1, p.s2, p.note,
       -- H(s1, s2) = |s1 - s2| + |s2 - s1|
       (SELECT COUNT(*) FROM (SELECT gram FROM v_qgram3 WHERE s = p.s1
                              EXCEPT
                              SELECT gram FROM v_qgram3 WHERE s = p.s2))
     + (SELECT COUNT(*) FROM (SELECT gram FROM v_qgram3 WHERE s = p.s2
                              EXCEPT
                              SELECT gram FROM v_qgram3 WHERE s = p.s1)) AS h,
       -- J(s1, s2) = |s1 ∩ s2| / |s1 ∪ s2|
       ROUND(1.0 * (SELECT COUNT(*) FROM (SELECT gram FROM v_qgram3 WHERE s = p.s1
                                          INTERSECT
                                          SELECT gram FROM v_qgram3 WHERE s = p.s2))
                 / (SELECT COUNT(*) FROM (SELECT gram FROM v_qgram3 WHERE s = p.s1
                                          UNION
                                          SELECT gram FROM v_qgram3 WHERE s = p.s2)), 3) AS jaccard,
       -- the same Jaccard with padded 3-grams
       ROUND(1.0 * (SELECT COUNT(*) FROM (SELECT gram FROM v_qgram3_padded WHERE s = p.s1
                                          INTERSECT
                                          SELECT gram FROM v_qgram3_padded WHERE s = p.s2))
                 / (SELECT COUNT(*) FROM (SELECT gram FROM v_qgram3_padded WHERE s = p.s1
                                          UNION
                                          SELECT gram FROM v_qgram3_padded WHERE s = p.s2)), 3) AS jaccard_padded,
       levenshtein(p.s1, p.s2) AS edit_distance
FROM stg_sim_pairs AS p;

-- ---------------------------------------------------------------------
-- q-gram index for entity resolution on 100,000+ names (filled in 07_entity_resolution.sql).
-- One row per (name, 3-gram): an inverted index from each 3-gram to the names that contain it.
-- It plays the role of a trigram index (PostgreSQL pg_trgm): to find candidate matches for a name we
-- only look at names that share 3-grams with it, instead of comparing every pair of names.
-- The index on gram is created after the table is filled (07), because building it once is cheaper.
-- ---------------------------------------------------------------------
CREATE TABLE stg_name_qgram (
    source TEXT NOT NULL CHECK (source IN ('A', 'B')),
    athlete_key INTEGER NOT NULL,   -- athlete id in that source
    gram TEXT NOT NULL,
    PRIMARY KEY (source, athlete_key, gram)
);
