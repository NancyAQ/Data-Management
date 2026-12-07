-- 00_setup.sql
-- Helper tables used by the later SQL files.
-- The pipeline deletes db/olympics.db before running this, so there is nothing to drop.

-- numbers 1..200: used to cut strings into q-grams (Lecture 7) and single characters
CREATE TABLE stg_numbers (n INTEGER PRIMARY KEY);

WITH RECURSIVE seq(n) AS (
    SELECT 1
    UNION ALL
    SELECT n + 1 FROM seq WHERE n < 200
)
INSERT INTO stg_numbers (n) SELECT n FROM seq;

-- month names, for parsing Olympedia birth dates such as '4 April 1949'
CREATE TABLE stg_month (name TEXT PRIMARY KEY, num INTEGER NOT NULL CHECK (num BETWEEN 1 AND 12));

INSERT INTO stg_month (name, num) VALUES
    ('January', 1), ('February', 2), ('March', 3), ('April', 4),
    ('May', 5), ('June', 6), ('July', 7), ('August', 8),
    ('September', 9), ('October', 10), ('November', 11), ('December', 12);
