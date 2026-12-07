-- Lecture 7 examples: every row returned is a measure with the wrong value (must be 0 rows).
-- IS NOT also catches NULL (e.g. if the pair is missing from stg_sim_pairs).
SELECT 'H(washington, woshington) should be 4' AS problem
WHERE (SELECT h FROM v_sim_pair WHERE s1 = 'washington' AND s2 = 'woshington') IS NOT 4
UNION ALL
SELECT 'J(washington, woshington) should be 0.6'
WHERE (SELECT jaccard FROM v_sim_pair WHERE s1 = 'washington' AND s2 = 'woshington') IS NOT 0.6
UNION ALL
SELECT 'levenshtein(William Cohen, Willliam Cohon) should be 2'
WHERE levenshtein('William Cohen', 'Willliam Cohon') IS NOT 2
UNION ALL
SELECT 'levenshtein(MCCOHN, COHEN) should be 3'
WHERE levenshtein('MCCOHN', 'COHEN') IS NOT 3
UNION ALL
SELECT 'levenshtein of equal strings should be 0'
WHERE levenshtein('washington', 'washington') IS NOT 0
UNION ALL
SELECT 'levenshtein against the empty string should be the length'
WHERE levenshtein('', 'abc') IS NOT 3;
