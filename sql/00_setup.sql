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

-- Letters that unaccent() (Unicode NFKD) cannot split into "letter + accent", plus a few look-alike
-- characters found in Source B names (Cyrillic / Greek letters typed inside Latin names, typographic
-- dashes and apostrophes). Applied in 04_clean.sql, one row after the other (map_id = 1, 2, 3, ...).
CREATE TABLE stg_char_map (
    map_id INTEGER PRIMARY KEY,
    ch TEXT NOT NULL UNIQUE,
    repl TEXT NOT NULL,
    note TEXT
);

INSERT INTO stg_char_map (map_id, ch, repl, note) VALUES
    (1,  'ł', 'l',  'Polish l with stroke'),
    (2,  'Ł', 'L',  'Polish L with stroke'),
    (3,  'ø', 'o',  'Danish / Norwegian o'),
    (4,  'Ø', 'O',  'Danish / Norwegian O'),
    (5,  'ı', 'i',  'Turkish dotless i'),
    (6,  'ß', 'ss', 'German sharp s'),
    (7,  'ə', 'e',  'Azerbaijani schwa'),
    (8,  'Ə', 'E',  'Azerbaijani schwa'),
    (9,  'æ', 'ae', 'ligature ae'),
    (10, 'Æ', 'AE', 'ligature AE'),
    (11, 'ð', 'd',  'Icelandic eth'),
    (12, 'Ð', 'D',  'Icelandic Eth'),
    (13, 'đ', 'd',  'd with stroke'),
    (14, 'Đ', 'D',  'D with stroke'),
    (15, 'þ', 'th', 'Icelandic thorn'),
    (16, 'Þ', 'Th', 'Icelandic Thorn'),
    (17, 'œ', 'oe', 'ligature oe'),
    (18, '’', '''', 'typographic apostrophe'),
    (19, '–', '-',  'en dash'),
    (20, '‐', '-',  'Unicode hyphen'),
    (21, 'о', 'o',  'Cyrillic o inside a Latin name (typo)'),
    (22, 'е', 'e',  'Cyrillic e inside a Latin name (typo)'),
    (23, 'а', 'a',  'Cyrillic a inside a Latin name (typo)'),
    (24, 'і', 'i',  'Cyrillic i inside a Latin name (typo)'),
    (25, 'В', 'B',  'Cyrillic B inside a Latin name (typo)'),
    (26, 'А', 'A',  'Cyrillic A inside a Latin name (typo)'),
    (27, 'ι', 'i',  'Greek iota inside a Latin name (typo)');
