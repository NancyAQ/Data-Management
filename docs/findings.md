# Data-quality findings

Every number here comes from a query or script that was actually run. Findings are grouped by the
noise types from Lecture 7 where that applies.

## Environment

- Python 3.10.9, SQLite library **3.39.4** (`sqlite3.sqlite_version`).
  This is enough for `STRICT` tables (≥ 3.37) and `RIGHT` / `FULL OUTER JOIN` (≥ 3.39).

## Raw files (from `src/download_data.py`)

Both datasets were downloaded from Kaggle with `kagglehub` (no login needed).

| Source | File | Physical lines (without header) | Notes |
|---|---|---|---|
| A | `athlete_events.csv` | 271,116 | matches the documented 271,116 rows |
| A | `noc_regions.csv` | (see below) | uses old Mac line endings (`\r` only), so a line count reads it as one line |
| B | `Olympic_Athlete_Bio.csv` | 155,861 | matches the documented 155,861 rows |
| B | `Olympic_Athlete_Event_Results.csv` | 316,834 | file starts with a UTF-8 byte-order mark |
| B | `Olympics_Games.csv` | 64 | |
| B | `Olympics_Country.csv` | 235 | |
| B | `Olympic_Results.csv` | 20,790 | long text fields contain line breaks, so lines ≠ rows |
| B | `Olympic_Games_Medal_Tally.csv` | 1,807 | |

First observations from the headers:
- Source A uses `NA` for missing values; Source B uses empty fields.
- Source B `born` is free text (e.g. `4 April 1949`), not a date.
- Source B `country` has a leading space (` Bulgaria`) — **inconsistent representation**.
- Source B sex is `Male` / `Female`; Source A uses `M` / `F` — **inconsistent representation** across sources.
- Event names are formatted differently: A `Swimming Men's 100 metres Freestyle`, B `100 metres, Men`.

Row counts as loaded into SQLite are in the staging section below.

## Staging (phase 2, `src/pipeline.py`)

Every CSV is loaded unchanged (all values as text) with Python's `csv` module, one transaction per file.
`stg_load_log` compares the records read with the line count of the file:

| Staging table | File | CSV records | Lines in file | Loaded rows |
|---|---|---|---|---|
| `stg_a_athlete_events` | `athlete_events.csv` | 271,116 | 271,116 | 271,116 |
| `stg_a_noc_regions` | `noc_regions.csv` | 230 | 230 | 230 |
| `stg_b_athlete_bio` | `Olympic_Athlete_Bio.csv` | 155,861 | 155,861 | 155,861 |
| `stg_b_event_results` | `Olympic_Athlete_Event_Results.csv` | 316,834 | 316,834 | 316,834 |
| `stg_b_games` | `Olympics_Games.csv` | 64 | 64 | 64 |
| `stg_b_country` | `Olympics_Country.csv` | 235 | 235 | 235 |
| `stg_b_medal_tally` | `Olympic_Games_Medal_Tally.csv` | 1,807 | 1,807 | 1,807 |

- No row has a different number of fields than its header.
- The real headers match the columns documented in the TODO / Kaggle pages for Source A (15 columns) and the
  B bio file (10 columns). The B event-results file has 11 columns: `edition, edition_id, country_noc, sport, event,
  result_id, athlete, athlete_id, pos, medal, isTeamSport`.
- `Olympic_Results.csv` (event descriptions) is not loaded: it is not needed for this project.

Helper functions (registered in `src/db.py`):
- `levenshtein('William Cohen', 'Willliam Cohon') = 2`, `levenshtein('MCCOHN', 'COHEN') = 3` — the lecture values.
- `unaccent('Müller Ødegård Łukasz Straße Ærø')` returns `Muller Ødegard Łukasz Straße Ærø`: NFKD removes accents
  but leaves letters that are not "letter + accent" (Ø, Ł, ß, Æ). These are mapped in SQL with a small
  character table during cleaning (phase 5).
