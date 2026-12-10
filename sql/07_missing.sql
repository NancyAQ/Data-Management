-- 07_missing.sql
-- Missing values (Lecture 7: "don't drop it!" - dropping athletes without a height or weight would bias every
-- statistic towards the recent Games, where the sources are complete).
-- Runs after entity resolution: a value known in the other source was already taken from there (06), which is
-- better than any imputation. What is still missing is imputed here.
--
-- Rules:
--   * the original values in stg_person stay NULL; imputed values go into stg_person_imputed with the method used
--   * default values from domain knowledge: medal NULL -> no medal (done in 04_clean.sql). For height and weight
--     there is no sensible default value.
--   * mean imputation (baseline): mean per (sport, sex)
--   * KNN imputation: the k nearest athletes of the same sport and sex by Euclidean distance on the known
--     attributes, each attribute divided by its standard deviation in the group so that centimetres, kilograms and
--     years count the same. The squared distance is used (same order, no square root needed).
--   * which method and which k: chosen by hiding known values and measuring the error (section 4)

-- =====================================================================
-- 1. Base table: one row per person with sex, main sport, birth year, height, weight
-- =====================================================================

-- main sport = the sport with the most participation rows (ties: alphabetical); B sport names mapped to A's
CREATE TABLE stg_person_sport (
    person_id INTEGER PRIMARY KEY,
    sport TEXT NOT NULL
);

INSERT INTO stg_person_sport (person_id, sport)
SELECT person_id, sport
FROM (SELECT person_id, sport,
             ROW_NUMBER() OVER (PARTITION BY person_id ORDER BY COUNT(*) DESC, sport) AS rn
      FROM (SELECT p.person_id, a.sport
            FROM stg_person p JOIN stg_a_clean a ON a.athlete_id = p.a_id
            UNION ALL
            SELECT p.person_id, COALESCE(m.sport, r.sport)
            FROM stg_person p
            JOIN stg_b_results_clean r ON r.athlete_id = p.b_id
            LEFT JOIN stg_sport_map m ON m.b_sport = r.sport)
      GROUP BY person_id, sport)
WHERE rn = 1;

CREATE TABLE stg_impute_base (
    person_id INTEGER PRIMARY KEY,
    sex TEXT NOT NULL,
    sport TEXT NOT NULL,
    birth_year INTEGER,
    height REAL,
    weight REAL
);

INSERT INTO stg_impute_base (person_id, sex, sport, birth_year, height, weight)
SELECT p.person_id, p.sex, s.sport, p.birth_year, p.height, p.weight
FROM stg_person p JOIN stg_person_sport s ON s.person_id = p.person_id;

CREATE INDEX idx_impute_base_group ON stg_impute_base (sport, sex, birth_year);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'missing: persons without height', 'missing values', 'after filling from the other source (06)', COUNT(*)
FROM stg_impute_base WHERE height IS NULL;
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'missing: persons without weight', 'missing values', 'after filling from the other source (06)', COUNT(*)
FROM stg_impute_base WHERE weight IS NULL;

-- =====================================================================
-- 2. Statistics per (sport, sex)
-- variance = AVG(x^2) - AVG(x)^2 (SQLite has no VARIANCE aggregate)
-- A group needs at least 10 known values; smaller groups (some demonstration sports) are not imputed.
-- =====================================================================

CREATE TABLE stg_impute_group (
    sport TEXT NOT NULL,
    sex TEXT NOT NULL,
    n_height INTEGER, sum_height REAL,             -- all persons with a height (for the mean)
    n_weight INTEGER, sum_weight REAL,             -- all persons with a weight (for the mean)
    n_complete INTEGER,                            -- persons with height, weight and birth year (for KNN)
    var_height REAL, var_weight REAL, var_year REAL,
    PRIMARY KEY (sport, sex)
);

INSERT INTO stg_impute_group (sport, sex, n_height, sum_height, n_weight, sum_weight)
SELECT sport, sex, COUNT(height), SUM(height), COUNT(weight), SUM(weight)
FROM stg_impute_base GROUP BY sport, sex;

UPDATE stg_impute_group
SET n_complete = c.n, var_height = c.vh, var_weight = c.vw, var_year = c.vy
FROM (SELECT sport, sex, COUNT(*) AS n,
             AVG(height * height) - AVG(height) * AVG(height) AS vh,
             AVG(weight * weight) - AVG(weight) * AVG(weight) AS vw,
             AVG(1.0 * birth_year * birth_year) - AVG(birth_year) * AVG(birth_year) AS vy
      FROM stg_impute_base
      WHERE height IS NOT NULL AND weight IS NOT NULL AND birth_year IS NOT NULL
      GROUP BY sport, sex) AS c
WHERE c.sport = stg_impute_group.sport AND c.sex = stg_impute_group.sex;

-- the complete persons are the neighbours for KNN
CREATE TABLE stg_impute_complete AS
SELECT b.person_id, b.sport, b.sex, b.birth_year, b.height, b.weight
FROM stg_impute_base b
JOIN stg_impute_group g ON g.sport = b.sport AND g.sex = b.sex
WHERE b.height IS NOT NULL AND b.weight IS NOT NULL AND b.birth_year IS NOT NULL
  AND g.n_complete >= 10 AND g.var_height > 0 AND g.var_weight > 0 AND g.var_year > 0;
CREATE INDEX idx_impute_complete ON stg_impute_complete (sport, sex, birth_year);

-- per birth year, for KNN on the birth year alone (persons missing both height and weight)
CREATE TABLE stg_impute_year AS
SELECT sport, sex, birth_year, COUNT(height) AS n_height, SUM(height) AS sum_height,
       COUNT(weight) AS n_weight, SUM(weight) AS sum_weight
FROM stg_impute_base WHERE birth_year IS NOT NULL
GROUP BY sport, sex, birth_year;
CREATE INDEX idx_impute_year ON stg_impute_year (sport, sex, birth_year);

ANALYZE stg_impute_base;
ANALYZE stg_impute_complete;
ANALYZE stg_impute_year;

-- =====================================================================
-- 3. KNN neighbours
-- Candidates: complete persons of the same sport and sex, born at most 5 years apart (blocking, like in entity
-- resolution: without it Athletics men compare every target with about 13,000 athletes). This is an approximation:
-- a neighbour born more than 5 years apart is never used, even if its other attribute is very close.
-- Neighbours are ranked by the scaled squared distance; the 50 nearest are stored, so several k can be compared.
--   weight missing: distance on (height, birth year)
--   height missing: distance on (weight, birth year)
-- The targets are the persons with a missing value AND an evaluation sample of persons whose value is known
-- (every 20th complete person, by person_id): for those the value is hidden and imputed, then compared.
-- =====================================================================

CREATE TABLE stg_knn_target (
    person_id INTEGER NOT NULL,
    target TEXT NOT NULL CHECK (target IN ('height', 'weight')),
    is_test INTEGER NOT NULL,        -- 1 = the value is known and hidden for the evaluation
    PRIMARY KEY (person_id, target)
);

INSERT INTO stg_knn_target (person_id, target, is_test)
SELECT person_id, 'weight', weight IS NOT NULL FROM stg_impute_base
WHERE height IS NOT NULL AND birth_year IS NOT NULL
  AND (weight IS NULL OR (weight IS NOT NULL AND person_id % 20 = 0));
INSERT INTO stg_knn_target (person_id, target, is_test)
SELECT person_id, 'height', height IS NOT NULL FROM stg_impute_base
WHERE weight IS NOT NULL AND birth_year IS NOT NULL
  AND (height IS NULL OR (height IS NOT NULL AND person_id % 20 = 0));

CREATE TABLE stg_knn_neighbour (
    person_id INTEGER NOT NULL,
    target TEXT NOT NULL,
    rn INTEGER NOT NULL,             -- 1 = nearest
    value REAL NOT NULL,             -- the neighbour's value of the target attribute
    PRIMARY KEY (person_id, target, rn)
);

INSERT INTO stg_knn_neighbour (person_id, target, rn, value)
SELECT person_id, target, rn, value
FROM (SELECT t.person_id, t.target,
             CASE t.target WHEN 'weight' THEN c.weight ELSE c.height END AS value,
             ROW_NUMBER() OVER (
                 PARTITION BY t.person_id, t.target
                 ORDER BY CASE t.target
                              WHEN 'weight' THEN (b.height - c.height) * (b.height - c.height) / g.var_height
                              ELSE (b.weight - c.weight) * (b.weight - c.weight) / g.var_weight END
                          + (b.birth_year - c.birth_year) * (b.birth_year - c.birth_year) / g.var_year,
                          c.person_id) AS rn
      FROM stg_knn_target t
      JOIN stg_impute_base b ON b.person_id = t.person_id
      JOIN stg_impute_group g ON g.sport = b.sport AND g.sex = b.sex
      CROSS JOIN stg_impute_complete c
          ON c.sport = b.sport AND c.sex = b.sex
         AND c.birth_year BETWEEN b.birth_year - 5 AND b.birth_year + 5
         AND c.person_id <> b.person_id)
WHERE rn <= 50;

-- KNN on the birth year alone, for persons missing both height and weight: all neighbours at the same distance
-- count (ties), so with k = 10 and 30 athletes born in the same year, all 30 are averaged.
-- Levels: distance d = |birth year difference|, at most 10. A level is used if fewer than k neighbours were
-- found at smaller distances. For a test person, the person itself is removed from its own level (d = 0).
-- Like the mean, only for groups with at least 10 known values.
CREATE TABLE stg_knn_year_target (
    person_id INTEGER PRIMARY KEY,
    is_test INTEGER NOT NULL
);

INSERT INTO stg_knn_year_target (person_id, is_test)
SELECT person_id, height IS NOT NULL FROM stg_impute_base
WHERE birth_year IS NOT NULL
  AND ((height IS NULL AND weight IS NULL) OR (height IS NOT NULL AND weight IS NOT NULL AND person_id % 20 = 0));

CREATE TABLE stg_knn_year_level (
    person_id INTEGER NOT NULL,
    d INTEGER NOT NULL,
    n_height INTEGER, sum_height REAL,
    n_weight INTEGER, sum_weight REAL,
    PRIMARY KEY (person_id, d)
);

INSERT INTO stg_knn_year_level (person_id, d, n_height, sum_height, n_weight, sum_weight)
SELECT t.person_id, abs(y.birth_year - b.birth_year) AS d,
       SUM(y.n_height) - CASE WHEN t.is_test AND abs(y.birth_year - b.birth_year) = 0 THEN 1 ELSE 0 END,
       SUM(y.sum_height) - CASE WHEN t.is_test AND abs(y.birth_year - b.birth_year) = 0 THEN b.height ELSE 0 END,
       SUM(y.n_weight) - CASE WHEN t.is_test AND abs(y.birth_year - b.birth_year) = 0 THEN 1 ELSE 0 END,
       SUM(y.sum_weight) - CASE WHEN t.is_test AND abs(y.birth_year - b.birth_year) = 0 THEN b.weight ELSE 0 END
FROM stg_knn_year_target t
JOIN stg_impute_base b ON b.person_id = t.person_id
CROSS JOIN stg_impute_year y
    ON y.sport = b.sport AND y.sex = b.sex AND y.birth_year BETWEEN b.birth_year - 10 AND b.birth_year + 10
GROUP BY t.person_id, abs(y.birth_year - b.birth_year);

-- k values that are compared
CREATE TABLE stg_knn_k (k INTEGER PRIMARY KEY);
INSERT INTO stg_knn_k (k) VALUES (1), (3), (5), (10), (20), (30), (50);

-- estimates for every k: from the stored neighbours, and from the levels (cumulative count of the closer levels)
CREATE TABLE stg_knn_estimate (
    person_id INTEGER NOT NULL,
    target TEXT NOT NULL,
    method TEXT NOT NULL,            -- 'knn' (other attribute + birth year) or 'knn_year' (birth year only)
    k INTEGER NOT NULL,
    estimate REAL,
    PRIMARY KEY (person_id, target, method, k)
);

INSERT INTO stg_knn_estimate (person_id, target, method, k, estimate)
SELECT n.person_id, n.target, 'knn', k.k, AVG(n.value)
FROM stg_knn_neighbour n JOIN stg_knn_k k ON n.rn <= k.k
GROUP BY n.person_id, n.target, k.k;

INSERT INTO stg_knn_estimate (person_id, target, method, k, estimate)
SELECT l.person_id, 'height', 'knn_year', k.k, SUM(l.sum_height) / SUM(l.n_height)
FROM (SELECT person_id, d, n_height, sum_height,
             COALESCE(SUM(n_height) OVER (PARTITION BY person_id ORDER BY d
                                          ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS closer
      FROM stg_knn_year_level WHERE n_height > 0) AS l
JOIN stg_knn_k k ON l.closer < k.k
JOIN stg_impute_base b ON b.person_id = l.person_id
JOIN stg_impute_group g ON g.sport = b.sport AND g.sex = b.sex
WHERE g.n_height >= 10
GROUP BY l.person_id, k.k;

INSERT INTO stg_knn_estimate (person_id, target, method, k, estimate)
SELECT l.person_id, 'weight', 'knn_year', k.k, SUM(l.sum_weight) / SUM(l.n_weight)
FROM (SELECT person_id, d, n_weight, sum_weight,
             COALESCE(SUM(n_weight) OVER (PARTITION BY person_id ORDER BY d
                                          ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS closer
      FROM stg_knn_year_level WHERE n_weight > 0) AS l
JOIN stg_knn_k k ON l.closer < k.k
JOIN stg_impute_base b ON b.person_id = l.person_id
JOIN stg_impute_group g ON g.sport = b.sport AND g.sex = b.sex
WHERE g.n_weight >= 10
GROUP BY l.person_id, k.k;

-- =====================================================================
-- 4. Evaluation: hidden known values, error of mean vs. KNN
-- Mean imputation for a test person leaves the person out: (sum - value) / (n - 1).
-- MAE = mean absolute error (cm or kg), RMSE = root mean squared error.
-- =====================================================================

CREATE TABLE stg_impute_eval (
    target TEXT NOT NULL,
    scenario TEXT NOT NULL,          -- which attributes are known
    method TEXT NOT NULL,
    k INTEGER,
    n INTEGER NOT NULL,
    mae REAL NOT NULL,
    rmse REAL NOT NULL
);

-- scenario: only one of height / weight is missing (the other one and the birth year are known)
INSERT INTO stg_impute_eval (target, scenario, method, k, n, mae, rmse)
SELECT e.target, 'other attribute + birth year known', 'knn', e.k, COUNT(*),
       ROUND(AVG(abs(e.estimate - CASE e.target WHEN 'height' THEN b.height ELSE b.weight END)), 2),
       ROUND(sqrt(AVG((e.estimate - CASE e.target WHEN 'height' THEN b.height ELSE b.weight END)
                    * (e.estimate - CASE e.target WHEN 'height' THEN b.height ELSE b.weight END))), 2)
FROM stg_knn_estimate e
JOIN stg_knn_target t ON t.person_id = e.person_id AND t.target = e.target AND t.is_test = 1
JOIN stg_impute_base b ON b.person_id = e.person_id
WHERE e.method = 'knn'
GROUP BY e.target, e.k;

-- scenario: height and weight both missing (only the birth year is known)
INSERT INTO stg_impute_eval (target, scenario, method, k, n, mae, rmse)
SELECT e.target, 'only birth year known', 'knn_year', e.k, COUNT(*),
       ROUND(AVG(abs(e.estimate - CASE e.target WHEN 'height' THEN b.height ELSE b.weight END)), 2),
       ROUND(sqrt(AVG((e.estimate - CASE e.target WHEN 'height' THEN b.height ELSE b.weight END)
                    * (e.estimate - CASE e.target WHEN 'height' THEN b.height ELSE b.weight END))), 2)
FROM stg_knn_estimate e
JOIN stg_knn_year_target t ON t.person_id = e.person_id AND t.is_test = 1
JOIN stg_impute_base b ON b.person_id = e.person_id
WHERE e.method = 'knn_year'
GROUP BY e.target, e.k;

-- the mean baseline on exactly the same test persons as each KNN scenario
INSERT INTO stg_impute_eval (target, scenario, method, k, n, mae, rmse)
SELECT x.target, x.scenario, 'mean (sport, sex)', NULL, COUNT(*),
       ROUND(AVG(abs(x.mean_loo - x.truth)), 2), ROUND(sqrt(AVG((x.mean_loo - x.truth) * (x.mean_loo - x.truth))), 2)
FROM (SELECT DISTINCT e.person_id, e.target,
             CASE e.method WHEN 'knn' THEN 'other attribute + birth year known' ELSE 'only birth year known' END AS scenario,
             CASE e.target WHEN 'height' THEN b.height ELSE b.weight END AS truth,
             CASE e.target WHEN 'height' THEN (g.sum_height - b.height) / (g.n_height - 1)
                           ELSE (g.sum_weight - b.weight) / (g.n_weight - 1) END AS mean_loo
      FROM stg_knn_estimate e
      JOIN stg_impute_base b ON b.person_id = e.person_id
      JOIN stg_impute_group g ON g.sport = b.sport AND g.sex = b.sex
      WHERE (e.method = 'knn' AND EXISTS (SELECT 1 FROM stg_knn_target t WHERE t.person_id = e.person_id
                                                                         AND t.target = e.target AND t.is_test = 1))
         OR (e.method = 'knn_year' AND EXISTS (SELECT 1 FROM stg_knn_year_target t WHERE t.person_id = e.person_id
                                                                                   AND t.is_test = 1))) AS x
GROUP BY x.target, x.scenario;

-- =====================================================================
-- 5. The imputed values (the original columns of stg_person are not changed)
-- Chosen from the evaluation (docs/findings.md, phase 7): KNN beats the mean in both scenarios, and k = 20 has
-- the smallest error (smaller k follows single neighbours too closely, larger k drifts back towards the mean).
-- Order: KNN on (other attribute, birth year) -> KNN on birth year -> mean (sport, sex) -> not imputed
-- (no birth year and fewer than 10 known values in the group).
-- =====================================================================

CREATE TABLE stg_person_imputed (
    person_id INTEGER PRIMARY KEY,
    height_imputed REAL,
    height_method TEXT,              -- NULL if the height is known (or could not be imputed)
    weight_imputed REAL,
    weight_method TEXT
);

INSERT INTO stg_person_imputed (person_id)
SELECT person_id FROM stg_impute_base WHERE height IS NULL OR weight IS NULL;

UPDATE stg_person_imputed
SET height_imputed = e.estimate, height_method = 'knn k=20 (weight, birth year)'
FROM stg_knn_estimate e
JOIN stg_knn_target t ON t.person_id = e.person_id AND t.target = 'height' AND t.is_test = 0
WHERE e.person_id = stg_person_imputed.person_id AND e.target = 'height' AND e.method = 'knn' AND e.k = 20;

UPDATE stg_person_imputed
SET weight_imputed = e.estimate, weight_method = 'knn k=20 (height, birth year)'
FROM stg_knn_estimate e
JOIN stg_knn_target t ON t.person_id = e.person_id AND t.target = 'weight' AND t.is_test = 0
WHERE e.person_id = stg_person_imputed.person_id AND e.target = 'weight' AND e.method = 'knn' AND e.k = 20;

UPDATE stg_person_imputed
SET height_imputed = e.estimate, height_method = 'knn k=20 (birth year)'
FROM stg_knn_estimate e
JOIN stg_knn_year_target t ON t.person_id = e.person_id AND t.is_test = 0
WHERE e.person_id = stg_person_imputed.person_id AND e.target = 'height' AND e.method = 'knn_year' AND e.k = 20
  AND stg_person_imputed.height_method IS NULL;

UPDATE stg_person_imputed
SET weight_imputed = e.estimate, weight_method = 'knn k=20 (birth year)'
FROM stg_knn_estimate e
JOIN stg_knn_year_target t ON t.person_id = e.person_id AND t.is_test = 0
WHERE e.person_id = stg_person_imputed.person_id AND e.target = 'weight' AND e.method = 'knn_year' AND e.k = 20
  AND stg_person_imputed.weight_method IS NULL;

UPDATE stg_person_imputed
SET height_imputed = g.sum_height / g.n_height, height_method = 'mean (sport, sex)'
FROM stg_impute_base b JOIN stg_impute_group g ON g.sport = b.sport AND g.sex = b.sex
WHERE b.person_id = stg_person_imputed.person_id AND b.height IS NULL
  AND stg_person_imputed.height_method IS NULL AND g.n_height >= 10;

UPDATE stg_person_imputed
SET weight_imputed = g.sum_weight / g.n_weight, weight_method = 'mean (sport, sex)'
FROM stg_impute_base b JOIN stg_impute_group g ON g.sport = b.sport AND g.sex = b.sex
WHERE b.person_id = stg_person_imputed.person_id AND b.weight IS NULL
  AND stg_person_imputed.weight_method IS NULL AND g.n_weight >= 10;

UPDATE stg_person_imputed SET height_imputed = ROUND(height_imputed, 1), weight_imputed = ROUND(weight_imputed, 1);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'missing: height imputed by ' || COALESCE(i.height_method, 'nothing (not imputed)'),
       'missing values: imputation', NULL, COUNT(*)
FROM stg_person_imputed i JOIN stg_impute_base b ON b.person_id = i.person_id
WHERE b.height IS NULL GROUP BY i.height_method;

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'missing: weight imputed by ' || COALESCE(i.weight_method, 'nothing (not imputed)'),
       'missing values: imputation', NULL, COUNT(*)
FROM stg_person_imputed i JOIN stg_impute_base b ON b.person_id = i.person_id
WHERE b.weight IS NULL GROUP BY i.weight_method;

-- checks (expected 0): an imputed value for a known value; an imputed value outside the known range of its group
INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: imputed value where the original is known', 'missing values (expected 0)', NULL, COUNT(*)
FROM stg_person_imputed i JOIN stg_impute_base b ON b.person_id = i.person_id
WHERE (b.height IS NOT NULL AND i.height_imputed IS NOT NULL) OR (b.weight IS NOT NULL AND i.weight_imputed IS NOT NULL);

INSERT INTO stg_dq_log (step, lecture_concept, description, rows_affected)
SELECT 'check: imputed value outside the range of known values in its (sport, sex)', 'missing values (expected 0)',
       NULL, COUNT(*)
FROM stg_person_imputed i
JOIN stg_impute_base b ON b.person_id = i.person_id
JOIN (SELECT sport, sex, MIN(height) AS min_h, MAX(height) AS max_h, MIN(weight) AS min_w, MAX(weight) AS max_w
      FROM stg_impute_base GROUP BY sport, sex) AS r ON r.sport = b.sport AND r.sex = b.sex
WHERE i.height_imputed NOT BETWEEN r.min_h - 0.05 AND r.max_h + 0.05
   OR i.weight_imputed NOT BETWEEN r.min_w - 0.05 AND r.max_w + 0.05;

-- helper tables that are not needed any more (the evaluation table and the estimates stay for the report)
DROP TABLE stg_knn_neighbour;
DROP TABLE stg_knn_year_level;
