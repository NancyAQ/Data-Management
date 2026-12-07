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
