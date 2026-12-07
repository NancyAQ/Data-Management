-- Lecture 7: the 3-grams of 'washington' (no padding) are {was, ash, shi, hin, ing, ngt, gto, ton}.
-- Returns the grams that are in one set but not the other: must be 0 rows.
WITH expected(gram) AS (
    VALUES ('was'), ('ash'), ('shi'), ('hin'), ('ing'), ('ngt'), ('gto'), ('ton')
)
SELECT 'unexpected' AS problem, gram FROM (
    SELECT gram FROM v_qgram3 WHERE s = 'washington'
    EXCEPT
    SELECT gram FROM expected)
UNION ALL
SELECT 'missing', gram FROM (
    SELECT gram FROM expected
    EXCEPT
    SELECT gram FROM v_qgram3 WHERE s = 'washington');
