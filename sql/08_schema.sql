-- 08_schema.sql
-- The final schema (design and reasons in docs/design.md).
-- Tables come from the E/R diagram (Lecture 4) and match the BCNF decomposition of the flat athlete_events table
-- (Lectures 5-6): athlete, games, event, athlete_games (age), games_event (city), participation.
--
-- SQLite specifics (kept to this file and commented):
--   * STRICT tables: only INTEGER, REAL, TEXT (and ANY); a value of the wrong type is rejected instead of being
--     stored as it is (normal SQLite tables would accept 'abc' in an INTEGER column)
--   * foreign keys are only enforced with PRAGMA foreign_keys = ON (src/db.py sets it on every connection)
--   * no CREATE ASSERTION (like most DBMSs): the cross-table rules are triggers with RAISE(ABORT, ...)
--
-- Foreign key policies (Lecture 4): the default (reject) unless written otherwise. ON UPDATE CASCADE where a key
-- may really change (a NOC code, an athlete id when two athletes are merged); ON DELETE CASCADE only for rows that
-- mean nothing without their parent (imputed values, review candidates).

-- =====================================================================
-- Entities
-- =====================================================================

CREATE TABLE country (
    noc TEXT PRIMARY KEY CHECK (length(noc) = 3 AND noc = upper(noc)),
    region TEXT,                     -- NULL for codes that are not a country (ROT, EOR, AIN, MIX, IFR, COR, UNK)
    notes TEXT
) STRICT;

CREATE TABLE sport (
    sport_id INTEGER PRIMARY KEY,
    name TEXT NOT NULL UNIQUE
) STRICT;

-- weak entity set: an event is identified within its sport ('1,000 metres' is a Speed Skating event and a Short
-- Track event). The key of the weak entity is (sport_id, gender, name); event_id is a shorter surrogate for the FKs.
CREATE TABLE event (
    event_id INTEGER PRIMARY KEY,
    sport_id INTEGER NOT NULL REFERENCES sport (sport_id) ON UPDATE CASCADE,
    gender TEXT NOT NULL CHECK (gender IN ('M', 'W', 'X')),     -- men, women, mixed / open
    name TEXT NOT NULL,
    UNIQUE (sport_id, gender, name)
) STRICT;

CREATE TABLE games (
    games_id INTEGER PRIMARY KEY,
    year INTEGER NOT NULL CHECK (year BETWEEN 1896 AND 2100),
    season TEXT NOT NULL CHECK (season IN ('Summer', 'Winter')),
    host_noc TEXT REFERENCES country (noc) ON UPDATE CASCADE,
    is_official INTEGER NOT NULL DEFAULT 1 CHECK (is_official IN (0, 1)),   -- 0: 1906 Intercalated Games
    UNIQUE (year, season)
) STRICT;

CREATE TABLE athlete (
    athlete_id INTEGER PRIMARY KEY,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    sex TEXT NOT NULL CHECK (sex IN ('M', 'F')),
    birth_year INTEGER CHECK (birth_year BETWEEN 1800 AND 2015),
    height_cm REAL CHECK (height_cm BETWEEN 120 AND 230),
    weight_kg REAL CHECK (weight_kg BETWEEN 25 AND 250),
    -- provenance: where each value came from
    source_a_id INTEGER UNIQUE,
    source_b_id INTEGER UNIQUE,
    birth_year_source TEXT CHECK (birth_year_source IN ('A', 'B')),
    height_source TEXT CHECK (height_source IN ('A', 'B')),
    weight_source TEXT CHECK (weight_source IN ('A', 'B')),
    -- tuple-level constraints
    CHECK (source_a_id IS NOT NULL OR source_b_id IS NOT NULL),
    CHECK ((birth_year IS NULL) = (birth_year_source IS NULL)),
    CHECK ((height_cm IS NULL) = (height_source IS NULL)),
    CHECK ((weight_kg IS NULL) = (weight_source IS NULL)),
    CHECK (height_cm IS NULL OR weight_kg IS NULL
           OR weight_kg / ((height_cm / 100) * (height_cm / 100)) >= 12)      -- BMI, see 05_inconsistency.sql
) STRICT;

-- weak entity set of athlete: an imputed value exists only for an athlete and is identified by the attribute.
-- The original column stays NULL (a trigger below makes sure the original really is missing).
CREATE TABLE athlete_imputed (
    athlete_id INTEGER NOT NULL REFERENCES athlete (athlete_id) ON UPDATE CASCADE ON DELETE CASCADE,
    attribute TEXT NOT NULL CHECK (attribute IN ('height_cm', 'weight_kg')),
    value REAL NOT NULL CHECK (value > 0),
    method TEXT NOT NULL,
    PRIMARY KEY (athlete_id, attribute)
) STRICT;

-- =====================================================================
-- Relationships
-- =====================================================================

-- "attends": athlete x Games, with the age (FD athlete, Games -> age)
CREATE TABLE athlete_games (
    athlete_id INTEGER NOT NULL REFERENCES athlete (athlete_id) ON UPDATE CASCADE,
    games_id INTEGER NOT NULL REFERENCES games (games_id),
    age INTEGER CHECK (age BETWEEN 10 AND 100),
    PRIMARY KEY (athlete_id, games_id)
) STRICT;

-- "held": which events took place at which Games, and in which city (FD Games, event -> city; 1956 Summer: the
-- equestrian events in Stockholm, everything else in Melbourne)
CREATE TABLE games_event (
    games_id INTEGER NOT NULL REFERENCES games (games_id),
    event_id INTEGER NOT NULL REFERENCES event (event_id),
    city TEXT NOT NULL,
    PRIMARY KEY (games_id, event_id)
) STRICT;

-- "participates": athlete x event x Games -> country (multiway relationship; an athlete competes in one event at
-- one Games for exactly one NOC). The two composite foreign keys are inclusion dependencies: the athlete attended
-- these Games, and the event was held at these Games.
CREATE TABLE participation (
    participation_id INTEGER PRIMARY KEY,
    athlete_id INTEGER NOT NULL,
    games_id INTEGER NOT NULL,
    event_id INTEGER NOT NULL,
    noc TEXT NOT NULL REFERENCES country (noc) ON UPDATE CASCADE,
    team_name TEXT,
    medal TEXT CHECK (medal IN ('Gold', 'Silver', 'Bronze')),           -- NULL = no medal
    source TEXT NOT NULL CHECK (source IN ('A', 'B')),
    source_row_id INTEGER NOT NULL,                                     -- raw_id of the staging row (lineage)
    UNIQUE (athlete_id, games_id, event_id),
    FOREIGN KEY (athlete_id, games_id) REFERENCES athlete_games (athlete_id, games_id) ON UPDATE CASCADE,
    FOREIGN KEY (games_id, event_id) REFERENCES games_event (games_id, event_id)
) STRICT;

-- =====================================================================
-- Entity resolution results (used by the app's review screen)
-- =====================================================================

-- a source id that belongs to an athlete but is not the athlete's own source_a_id / source_b_id: a duplicate
-- that was merged into this athlete. Keeps the history of every merge.
CREATE TABLE athlete_alias (
    alias_id INTEGER PRIMARY KEY,
    athlete_id INTEGER NOT NULL REFERENCES athlete (athlete_id) ON UPDATE CASCADE,
    source TEXT NOT NULL CHECK (source IN ('A', 'B')),
    source_id INTEGER NOT NULL,
    match_jaccard REAL CHECK (match_jaccard BETWEEN 0 AND 1),
    match_edit_distance INTEGER CHECK (match_edit_distance >= 0),
    method TEXT NOT NULL,
    decided_at TEXT NOT NULL DEFAULT (datetime('now')),
    UNIQUE (source, source_id)
) STRICT;

-- pairs that may be the same person, left for a manual decision
CREATE TABLE match_candidate (
    candidate_id INTEGER PRIMARY KEY,
    athlete_id_1 INTEGER NOT NULL REFERENCES athlete (athlete_id) ON UPDATE CASCADE ON DELETE CASCADE,
    athlete_id_2 INTEGER NOT NULL REFERENCES athlete (athlete_id) ON UPDATE CASCADE ON DELETE CASCADE,
    jaccard REAL CHECK (jaccard BETWEEN 0 AND 1),
    edit_distance INTEGER CHECK (edit_distance >= 0),
    reason TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'rejected')),   -- merged pairs: athlete_alias
    CHECK (athlete_id_1 < athlete_id_2),
    UNIQUE (athlete_id_1, athlete_id_2)
) STRICT;

-- =====================================================================
-- Triggers instead of assertions (Lecture 4)
-- =====================================================================

-- Assertion: an athlete's sex matches the event gender ('M' events: men, 'W' events: women, 'X': both).
-- Exception found in the data (docs/findings.md, phase 3): the coxswain of a rowing boat may be of either sex
-- (2020: three men coxed women's eights, one woman the men's eight).
-- An assertion would have to be checked on every table it reads, so there is a trigger for each change that can
-- break it: a new participation, a changed participation, a changed sex.
CREATE TRIGGER trg_participation_sex_insert
BEFORE INSERT ON participation
WHEN EXISTS (SELECT 1 FROM athlete a, event e, sport s
             WHERE a.athlete_id = NEW.athlete_id AND e.event_id = NEW.event_id AND s.sport_id = e.sport_id
               AND ((e.gender = 'M' AND a.sex = 'F') OR (e.gender = 'W' AND a.sex = 'M'))
               AND NOT (s.name = 'Rowing' AND (e.name LIKE '%Eights%' OR e.name LIKE '%Coxed%')))
BEGIN
    SELECT RAISE(ABORT, 'athlete sex does not match the event gender');
END;

CREATE TRIGGER trg_participation_sex_update
BEFORE UPDATE OF athlete_id, event_id ON participation
WHEN EXISTS (SELECT 1 FROM athlete a, event e, sport s
             WHERE a.athlete_id = NEW.athlete_id AND e.event_id = NEW.event_id AND s.sport_id = e.sport_id
               AND ((e.gender = 'M' AND a.sex = 'F') OR (e.gender = 'W' AND a.sex = 'M'))
               AND NOT (s.name = 'Rowing' AND (e.name LIKE '%Eights%' OR e.name LIKE '%Coxed%')))
BEGIN
    SELECT RAISE(ABORT, 'athlete sex does not match the event gender');
END;

CREATE TRIGGER trg_athlete_sex_update
BEFORE UPDATE OF sex ON athlete
WHEN EXISTS (SELECT 1 FROM participation p, event e, sport s
             WHERE p.athlete_id = NEW.athlete_id AND e.event_id = p.event_id AND s.sport_id = e.sport_id
               AND ((e.gender = 'M' AND NEW.sex = 'F') OR (e.gender = 'W' AND NEW.sex = 'M'))
               AND NOT (s.name = 'Rowing' AND (e.name LIKE '%Eights%' OR e.name LIKE '%Coxed%')))
BEGIN
    SELECT RAISE(ABORT, 'athlete sex does not match the gender of an event the athlete took part in');
END;

-- an imputed value only where the original value is missing
CREATE TRIGGER trg_imputed_only_missing
BEFORE INSERT ON athlete_imputed
WHEN EXISTS (SELECT 1 FROM athlete a
             WHERE a.athlete_id = NEW.athlete_id
               AND ((NEW.attribute = 'height_cm' AND a.height_cm IS NOT NULL)
                    OR (NEW.attribute = 'weight_kg' AND a.weight_kg IS NOT NULL)))
BEGIN
    SELECT RAISE(ABORT, 'the original value is known, nothing to impute');
END;

-- a source id is either an athlete's own id or an alias, never both (keeps athlete_alias consistent on merge)
CREATE TRIGGER trg_alias_not_own_id
BEFORE INSERT ON athlete_alias
WHEN EXISTS (SELECT 1 FROM athlete a
             WHERE (NEW.source = 'A' AND a.source_a_id = NEW.source_id)
                OR (NEW.source = 'B' AND a.source_b_id = NEW.source_id))
BEGIN
    SELECT RAISE(ABORT, 'this source id is still the own id of an athlete');
END;
