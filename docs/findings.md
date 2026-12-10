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
- The real headers match the columns documented on the Kaggle pages for Source A (15 columns) and the
  B bio file (10 columns). The B event-results file has 11 columns: `edition, edition_id, country_noc, sport, event,
  result_id, athlete, athlete_id, pos, medal, isTeamSport`.
- `Olympic_Results.csv` (event descriptions) is not loaded: it is not needed for this project.

Helper functions (registered in `src/db.py`):
- `levenshtein('William Cohen', 'Willliam Cohon') = 2`, `levenshtein('MCCOHN', 'COHEN') = 3` — the lecture values.
- `unaccent('Müller Ødegård Łukasz Straße Ærø')` returns `Muller Ødegard Łukasz Straße Ærø`: NFKD removes accents
  but leaves letters that are not "letter + accent" (Ø, Ł, ß, Æ). These are mapped in SQL with a small
  character table during cleaning (phase 5).

## Profiling (phase 3, `sql/02_profile.sql`)

Run with `python src/run_sql.py sql/02_profile.sql`. Query ids (P01 …) refer to that file.

**Size (P01).** Source A: 271,116 rows for 135,571 athletes. Source B: 155,861 athletes in the bio file and
316,834 result rows for 155,867 distinct athlete ids.

### Missing values

| Column | Source A rows missing (`NA`) | Source B bio rows missing (empty) |
|---|---|---|
| Age / birth date | 9,474 of 271,116 (Age) | 4,053 of 155,861 (`born`) |
| Height | 60,171 | 50,749 |
| Weight | 62,875 | 50,749 |
| Medal | 231,333 `NA` = **no medal** (not unknown) | 272,147 empty of 316,834 = no medal |

- Source B height and weight are always missing together (P58: 50,749 both missing, 0 only one).
- **Missingness is not random — selection-bias risk (P05, P06, P08).** In Source A, Height is missing for
  82–88 % of rows in every decade 1890–1940 and 69.1 % in the 1950s, but only 0.7–6.1 % from the 1960s on
  (the 1990s are an exception with 14.4 %). By sport, Art Competitions miss Height in 98.4 % of rows, while e.g.
  Short Track Speed Skating miss only 3.0 %. In Source B, athletes born before 1920 miss Height in 71–100 % of
  cases, and athletes born in the 2000s miss it in 79.1 % (recent athletes whose bio is not filled in yet).
  So **dropping rows with missing Height/Weight would remove almost all early athletes** and bias any
  "height over time" or "body type per sport" result towards modern Games. Missing values are therefore kept
  (NULL) and imputed in separate columns (phase 7).

### Outliers

- Source A ranges (P09): Age 10–97, Height 127–226 cm, Weight 25–214 kg. Source B (P15): Height 127–226,
  Weight 25–210 (numeric values only).
- Percentiles (P10, P11, one value per athlete): Height 1st percentile 127–153 cm, median 176, 100th 201–226;
  Weight 1st percentile 25–45 kg, median 70, 100th 115–214.
- Ages > 65 are almost all Art Competitions (237 rows, up to 97), then Equestrianism, Sailing, Shooting, Archery
  (P12). The two oldest (97 and 96) are John Quincy Adams Ward (1928) and Winslow Homer (1932) — both had died
  before those Games; their works were exhibited. Age is computed from the birth year, so the value is "real"
  for the source but does not describe a living competitor. **Decision: keep** (real data), mention in the report.
- Youngest: Dimitrios Loundras, 10, Gymnastics 1896 (bronze) — a known real case. **Keep.**
- Extreme height / weight rows (P14 vs P16): the same 17 athletes appear in both sources with the same values —
  so these are real (e.g. Yao Ming 226 cm, gymnasts of 25–28 kg). One exception: **Albert "Al" Zerhusen
  (Football) has 183 cm / 28 kg in Source A, but 82 kg in Source B** — a digit swap in A. This is a clear error
  and is repaired with an update-based repair using the value from Source B (phase 6).

### Typo / pattern violations

- Source A (P17): Sex, Season, NOC, Games format, Medal, Age/Height/Weight are all well-formed (0 violations).
  1,058 Weight values have decimals (e.g. `62.5`) — valid. 81 names have leading/trailing spaces, 237 double spaces.
- Source B (P18, P19):
  - 961 Weight values are **ranges** like `80-82` or `75-78` instead of a number.
  - Every `country` value (155,861) starts with a space.
  - 1,581 names have leading/trailing spaces; e.g. ` Vincent`, ` Abdul Rashid` — athletes known by one name only.
  - `born` formats: `d Month yyyy` 149,211; `Month yyyy` 95; `yyyy` 2,267; `(circa yyyy)` 58;
    `(yyyy or yyyy)` 38; a **birth place instead of a date** (`in Paris, Paris (FRA)`) 137; other 2; empty 4,053.
  - 323 result rows belong to editions that are not regular Summer/Winter Games (P20):
    `1906  Intercalated Games` (23 rows, note the double space) and `1956 Equestrian Olympics` (300 rows).

### Inconsistent representation

- **Accents (P21):** Source A contains **0 names with non-ASCII letters**; Source B has 27,075. Source A did not
  transliterate accented letters — it **deleted** them: `Roberto Dueas Hernndez` (B: `Roberto Dueñas`),
  `Marek Galiski` (B: `Marek Galiński`), team `Union des Socits Franais de Sports Athletiques`. This makes exact
  name matching impossible and is the main reason for similarity-based entity resolution.
- **Name format (P22–P24):** Source A uses full names with middle names, nicknames in quotes and maiden/married
  names in parentheses: 12,368 athletes with quotes, 7,607 with parentheses (e.g. `Cornelia "Cor" Aalten
  (-Strannood)`, `Arvydas Romas Sabonis`). Source B uses the short common name (`Arvydas Sabonis`) and adds
  disambiguation markers in a few names (`Yang Yang (A)`, ` Fahy (1)`).
- **Name changes over time (P55):** in Source B, 1,484 athletes have a name in the results file different from
  their bio name, e.g. bio `Kati Sundqvist-Venäläinen`, results `Kati Sundqvist` and `Kati Venäläinen`.
- **Team suffixes (P25, P26):** 6,148 Source A rows (381 team names) end in `-1`, `-2`, … (`United States-1`).
- **Sex coding:** A `M`/`F`, B `Male`/`Female`.
- **Event names (P28):** A `Swimming Men's 100 metres Freestyle`, B `100 metres Freestyle, Men`.
- **Sport names (P29, P59):** 6 sports only in A, 52 only in B. Partly a different granularity — A `Cycling`,
  `Gymnastics`, `Equestrianism`, `Canoeing` vs B `Cycling Road` / `Cycling Track`, `Artistic Gymnastics`,
  `Equestrian Jumping` / `Dressage` / `Eventing`, `Canoe Sprint` / `Slalom`; partly renamed (`Synchronized Swimming`
  → `Artistic Swimming`), one case difference (`Basque Pelota` vs `Basque pelota`), and partly sports that A does
  not contain at all: demonstration and other non-medal events (e.g. Ballooning 1900, American Football 1904,
  Firefighting 1900) and the new sports of 2020 (Karate, Skateboarding, Surfing, Sport Climbing).
- **City names (P27):** A uses English names (`Munich`, `Montreal`, `Mexico City`), B local names (`München`,
  `Montréal`, `Ciudad de México`).

### Duplicates

- **Source A (P30–P33):** 612 groups of exact duplicate rows, 1,385 extra rows. 1,315 of them are in **Art
  Competitions** (one artist submitted several works to the same event, e.g. Louis-Martin Rey 3× in two 1928
  architecture events); the rest are Sailing 37, Cycling 32, Equestrianism 1 — e.g. 1908 Cycling Men's Sprint,
  where several riders appear twice with identical values in every column. **Decision:** these are not separate participations of a
  person in an event; one row per (athlete, Games, event) is kept and the others are recorded in
  `stg_dq_removed_rows` (phase 5).
- **Source B (P34, P35, P56, P57):** 559 groups, 1,208 extra exact rows (1,191 in Art Competitions). Beyond exact
  duplicates, 925 (result, athlete) pairs appear more than once with *different* values, e.g. 1900 High Jump:
  Giangiorgio Trissino with `=1 Gold`, `4` and `AC`; 2022 Monobob: Lidiya Hunko with `DQ` and `20`.
  Here a deterministic rule is needed (keep the row with a medal / the best position) — phase 6.
- Source B bio: 0 exact duplicates (P36).

### Constraint violations

**Keys and FDs (P37–P45).** Checked with `GROUP BY lhs HAVING COUNT(DISTINCT rhs) > 1`:

| Dependency | Violations | Interpretation |
|---|---|---|
| A: `ID → Name`, `ID → Sex` | 0, 0 | holds |
| B bio: `athlete_id` is a key | 0 | holds |
| A: `ID → Height, Weight` | 0 | holds: A stores one height/weight per athlete, not per Games |
| A: birth year (`Year − Age`) per ID | 0 with spread > 1 (2,990 with spread 1) | holds; spread 1 is normal (birthday before/after the Games) |
| A: `Games → Year, Season` and back | 0 | holds |
| A: `Games → City` | **1** | 1956 Summer: Melbourne (4,829 rows) and Stockholm (298, equestrian events) — a real-world fact |
| A: `Event → Sport` | 0 | holds |
| A: `Team → NOC` | 43 | mixed teams of early Games (`United States/Great Britain`, clubs with members from several NOCs) — real |
| A: `ID → NOC` | 1,570 | athletes who changed country — real; but `ID, Games → NOC` has 0 violations |
| A: `ID, Games → Age` | 0 | holds |
| B: `athlete_id → athlete name` (results) | 1,436 | name changes over time (see above) |
| B: `edition, sport, event → result_id` | 103 | early Games (e.g. 1900 Polo with 8 results) where several competitions share one event name |

**Inclusion dependencies (P46, P47).** Anti-joins with `NOT EXISTS`:

| Inclusion dependency | Violating values | Rows |
|---|---|---|
| `A.athlete_events[NOC] ⊆ A.noc_regions[NOC]` | 1 (`SGP`) | 349 — Singapore is `SIN` in the NOC file but `SGP` in the events |
| `B.event_results[athlete_id] ⊆ B.athlete_bio[athlete_id]` | 6 | 7 (e.g. Hans-Joachim Hannemann, Rowing 1936, bronze) |
| `B.athlete_bio[athlete_id] ⊆ B.event_results[athlete_id]` | 0 | 0 |
| `B.event_results[NOC] ⊆ B.country[NOC]` | 0 | 0 |
| `B.event_results[NOC] ⊆ A.noc_regions[NOC]` | 5 | 2,043: `ROC` 1,185, `SGP` 399, `LBN` 377 (A uses `LIB` for Lebanon), `EOR` 47 (refugee team; A uses `ROT`), `COR` 35 (joint Korea team 2018) |
| `B.event_results[edition] ⊆ B.games[edition]` | 2 | 323 (the Intercalated and Equestrian editions) |

**Sex vs event gender (P53, P54).** Source A: 0 violations. Source B: 3 women in Men's events and 8 men in
Women's events — and all are real: 4 coxswains of rowing eights in 2020 (mixed-sex coxing is allowed), the male
guides of visually impaired skiers in the 1988 B1 women's race (a demonstration event), and Stamata Revithi and
"Melpomene", who ran the 1896 marathon unofficially. So a strict "sex must match event gender" constraint would
reject real data — the trigger in phase 9 must allow these cases.

### Team-medal inflation (P48, P49)

A team medal appears once per team member. Counting rows gives 39,783 medals in Source A; counting one medal per
(Games, Event, NOC, Medal) gives 18,905. For the USA: 5,637 naive vs 2,823. The medal table must count one medal
per team.

### Overlap of the two sources (P50–P52)

- Games in both sources: every Summer/Winter Games 1896–2016. Only in B: 2018 Winter, 2020 Summer, 2022 Winter
  (25,420 rows), plus the 1956 Equestrian edition (300 rows) that A files under `1956 Summer` (Stockholm).
- **1906:** A has a full `1906 Summer` Games (1,733 rows) in Athina; B has only 23 rows labelled
  `1906  Intercalated Games` (the IOC does not count them as official Games).
- B lists more athletes per Games than A, especially in early Games (1900: 2,165 vs 1,224; 1904: 1,364 vs 650),
  because B includes demonstration and non-medal events. From the 1950s on the difference is small (e.g. 1960 Winter:
  670 vs 665).
- Medal rows 1896–2016: A 13,372 gold / 13,116 silver / 13,295 bronze; B 13,804 / 13,429 / 13,621.

## Similarity measures (phase 4, `sql/03_similarity.sql`)

The measures from Lecture 7 are written in SQL: 3-grams with `substr` and the numbers table, H with `EXCEPT`,
Jaccard with `INTERSECT` / `UNION`, and edit distance with the registered `levenshtein()` function.
The lecture examples are checked in `sql/tests/test_similarity_*.sql` (both return 0 rows):
3-grams of `washington` = {was, ash, shi, hin, ing, ngt, gto, ton}; H(washington, woshington) = 4;
J(washington, woshington) = 0.6; `levenshtein('William Cohen', 'Willliam Cohon')` = 2; `levenshtein('MCCOHN', 'COHEN')` = 3.
With padding, `washington` has 12 grams (`##w #wa was … on$ n$$`).

Results on the lecture pairs and on pairs from our data (`v_sim_pair`):

| s1 | s2 | H | Jaccard | Jaccard (padded) | Edit distance |
|---|---|---|---|---|---|
| washington | woshington | 4 | 0.600 | 0.600 | 1 |
| William Cohen | Willliam Cohon | 5 | 0.643 | 0.632 | 2 |
| MCCOHN | COHEN | 5 | 0.167 | 0.154 | 3 |
| roberto dueas | roberto duenas | 5 | 0.643 | 0.722 | 1 |
| marek galiski | marek galinski | 5 | 0.643 | 0.722 | 1 |
| arvydas romas sabonis | arvydas sabonis | 5 | 0.722 | 0.773 | 6 |
| anna smith | hanna schmidt | 11 | 0.267 | 0.174 | 5 |

What this shows for our data:
- A letter deleted by Source A (`dueas` vs `duenas`) costs only 1 edit, and Jaccard stays high — easy matches.
- An extra middle name in Source A keeps Jaccard high (0.722) but gives edit distance 6: edit distance on the full
  name would reject a true match. So the verification step compares names **after** removing the parts that only
  Source A has (middle names, nicknames, maiden names) — see phase 8.
- Two different people with similar names (`anna smith` / `hanna schmidt`) have a low Jaccard (0.267) and are
  pruned in step 1, as the lecture's rule "Jaccard for pruning, edit distance to remove false positives" intends.
- Padding raises Jaccard for short names where the difference is in the middle, because the first and last
  letters get extra grams that both names share.

`stg_name_qgram(source, athlete_key, gram)` is the inverted q-gram index for 100,000+ names (filled in phase 8):
it plays the role of a trigram index — candidates for a name are only the names that share 3-grams with it.

## Cleaning (phase 5, `sql/04_clean.sql`)

All cleaning is done in SQL on typed copies of the raw tables (`stg_a_clean`, `stg_b_bio_clean`,
`stg_b_results_clean`); the raw tables are never changed, so every original value is still
reachable through `raw_id`. Every step writes one row to `stg_dq_log` with the number of affected rows
(`changes()`); every repaired value is in `stg_dq_changed_values`, every removed row in `stg_dq_removed_rows`.

| Step | Lecture concept | Rows |
|---|---|---|
| A: Age / Height / Weight `NA` → NULL | missing values (kept, not dropped) | 9,474 / 60,171 / 62,875 |
| A: Medal `NA` → NULL = "no medal" | default value from domain knowledge | 231,333 |
| A: names trimmed, double spaces collapsed | inconsistent representation | 310 |
| A: team suffix removed into `team_clean` (`United States-1` → `United States`) | inconsistent representation | 6,148 |
| A: exact duplicate rows deleted | duplicates, deletion-based | 1,385 |
| B: sex `Male`/`Female` → `M`/`F` | inconsistent representation | 155,861 |
| B: country trimmed | inconsistent representation | 155,861 |
| B: names trimmed / double spaces collapsed | inconsistent representation | 1,582 |
| B: Height / Weight empty → NULL | missing values | 50,749 / 50,749 |
| B: weight range `a-b` → midpoint | pattern violation, update-based repair | 937 |
| B: two weights `a, b` → midpoint | pattern violation, update-based repair | 21 |
| B: decimal comma `77,5` → 77.5 | inconsistent representation, update-based repair | 1 |
| B: invisible character around a weight | typo, update-based repair | 2 |
| B: birth date parsed: `d Month yyyy` / `Month yyyy` / `yyyy` / `(circa yyyy)` / `(yyyy or yyyy)` | inconsistent representation | 149,211 / 95 / 2,267 / 58 / 38 |
| B: birth date not parseable (birth place or other text) → NULL | pattern violation | 139 |
| B: birth date empty | missing values | 4,053 |
| B: 1906 Intercalated and 1956 Equestrian editions mapped to `1906 Summer` / `1956 Summer` | inconsistent representation | 323 |
| B: empty medal → NULL = "no medal" | default value from domain knowledge | 272,147 |
| B: exact duplicate result rows deleted | duplicates, deletion-based | 1,208 |
| names: nickname in quotes removed (`name_core`) | inconsistent representation | 12,365 |
| names: `(...)` parts removed (`name_core`) | inconsistent representation | 7,612 |
| names: letters without an accent decomposition mapped (ł, ø, ß, ə, Cyrillic look-alikes …) | inconsistent representation / typo | 2,462 |
| outliers kept: age > 65 / age < 12 / extreme height or weight (athletes) | outlier, kept as real | 144 / 14 / 18 |

Checks logged at the end, all 0: values that did not convert to a number (`typeof()`), names with double spaces,
normalized names with non-ASCII letters, events whose gender (M / W / X) was not recognised.

Notes on the decisions:
- **Weight ranges:** the true weight lies inside the range, so the midpoint is off by at most half the width.
  Of the 937 ranges, 851 (90.8 %) are 10 kg wide or less; the widest is 60 kg. Two ranges were written
  backwards (width −8 and −28); the midpoint formula gives the same result in both directions.
- **Birth dates:** `(yyyy or yyyy)` keeps the first year and `birth_precision = 'one of two years'`, `(circa yyyy)`
  keeps the year with precision `circa`, so later steps can treat these as approximate (±1 year in matching).
- **Character map:** `unaccent()` (Unicode NFKD) cannot split letters like ł, ø, ß, æ, ð, ı into a base letter plus an
  accent. They are mapped with `stg_char_map` (27 rows, applied with a recursive CTE). The map also fixes
  **mixed-script typos**: a few Source B names contain Cyrillic `о`, `е`, `а`, `і`, `В`, `А` or a Greek `ι` inside a
  Latin name — they look identical on screen but would never match.
- **Name forms for matching** (`stg_name_norm`, 135,571 A + 155,867 B athletes; built at the start of
  `sql/07_entity_resolution.sql`, after phase 6 has added the 6 missing B athletes):
  `name_core` drops nicknames and `(...)` parts; `name_norm` is lower case ASCII without punctuation;
  for Source B, `name_a_style` additionally **deletes every non-ASCII letter**, i.e. it reproduces the way
  Source A stored names. Example: B `Roberto Dueñas` → `name_norm` `roberto duenas`, `name_a_style` `roberto dueas`;
  A `Roberto Dueas Hernndez` → `roberto dueas hernndez`.
- Duplicates that are **not exact** (same athlete, Games and event but a different medal or team) are a
  key violation and are handled in phase 6.

## Inconsistencies and repairs (phase 6, `sql/05_inconsistency.sql`)

| Violation | Repair (Lecture 7) | Rows |
|---|---|---|
| B: FD `result_id → is_team_sport` (2022 Women's Monobob listed as team *and* individual, 20 + 20 rows) | update-based; majority vote is a tie, so domain knowledge decides (monobob = one-person event) | 20 |
| A: key (athlete, Games, event) — e.g. one row with a medal and one with `NA` (80 groups), or two different boats (20 groups) | deletion-based; keep the row with the best medal | 95 |
| B: key (athlete, Games, sport, event) — athletes listed once per match / round in early tournaments (1900 Polo, 1904 Tennis) and the Monobob rows | deletion-based; keep best medal, then best final position | 1,218 |
| B country file: key `noc` (`ROC` twice) | deletion-based; keep the longer name | 1 |
| IND `NOC ⊆ country` (SGP in A; ROC, SGP, LBN, EOR, COR in B) and AIN, MIX | insertion into the integrated country table (Source A list + B-only codes) | 7 NOCs |
| IND `B bio NOC ⊆ country` (IFR) | insertion | 1 NOC |
| Tuvalu: region `NA` although the notes say `Tuvalu` | update-based | 1 |
| Sport names between the sources: B splits A's sports into disciplines (`Cycling Road`, `Cycling Track` → `Cycling`; `Canoe Sprint` → `Canoeing`; `Equestrian Jumping` → `Equestrianism`) or uses the newer name (`Artistic Swimming` → `Synchronized Swimming`) — found by comparing the sports of matched athletes at the same Games | mapping table `stg_sport_map` (17 B names → A names; sports only in B keep their name) | 54,505 B rows |
| IND `B.results[athlete_id] ⊆ B.bio[athlete_id]` | insertion of 6 stub bio rows (name and NOC from the results, sex from the event gender; Hoka Iwabuchi's Open art event: sex from the Source A athlete with the same name at the same Games) | 6 |
| Tuple-level constraint `BMI ≥ 12` (Al Zerhusen in A; Léia Silva in A and B) | update-based to NULL (unknown) | 2 A rows + 1 B row |

**Why these rules:**
- *Minimal repair.* Finding a minimal repair is NP-hard in general (Lecture 7). Each rule here deletes or changes
  only the tuples inside a violating group, and keeps exactly one tuple per key, so the repair is minimal for each
  group: no group loses more rows than necessary.
- *Deletion vs. insertion for NOC codes.* Deleting the 349 Singapore rows of Source A (or 2,043 B rows) would lose
  real participations. The violation is in the *referenced* relation (an incomplete country list), so the repair adds
  the missing tuples there. Note: Singapore now has two codes (`SIN` from the A file, `SGP` used by both sources'
  results); both map to region `Singapore`.
- *Best medal.* When one participation has a medal row and a no-medal row, the medal row is the more informative one
  and it is what the official medal tables count.
- *BMI.* The lightest real athletes in the data have a BMI of about 13.7 (gymnasts); values above 50 are real
  super-heavyweights and appear identically in both sources. A weight of 28 kg at 183 cm is impossible, so the weight
  is set to unknown rather than kept. For Zerhusen, Source B has a plausible value (82 kg) that is used when the two
  records are merged (phase 8); for Léia Silva both sources have the same impossible value, so it stays unknown and
  is imputed (phase 7).

**FD violations that are real-world facts — not repaired, they shape the schema (`docs/design.md`):**

| FD | Violations | Consequence for the schema |
|---|---|---|
| A: `Games → City` | 1 (1956: Melbourne + Stockholm) | separate `games_city` table |
| A: `athlete → NOC` | 1,570 athletes | NOC belongs to the participation, not the athlete |
| A: `team → NOC` | 43 teams | team name belongs to the participation |
| B: `(athlete, Games) → NOC` | 69 (after the key repair) | NOC belongs to the participation |
| B: `athlete_id → name in results` | 1,485 athletes | one canonical name per athlete (bio name); names at the Games are not stored as separate athletes |

Checks after this phase (all 0): key violations in A and B, NOC codes missing from the country table, B results
without a bio row, FD `result_id → sport, event, is_team_sport`.

## Entity resolution and integration (phase 8, `sql/06_entity_resolution.sql`)

Runs before the imputation (phase 7): a value missing in one source but present for the same person in the other
source is a real value, better than any imputed one. Run time: about 4.5 minutes (the full pipeline about 5.5).

**Method** (Lecture 7, "Jaccard for pruning, then edit distance to remove false positives"):

| Step | What | Pairs |
|---|---|---|
| name forms | nicknames and `(...)` parts removed, unaccent + character map, lower case; B names also written the way A stores them (non-ASCII letters deleted: `Gößner` → `gner`) | — |
| blocking, pass 1 | q-gram index: same sex, birth year ±1, ≥ 3 shared rare 3-grams (document frequency ≤ 1,500) | 305,521 candidates |
| step 1, pass 1 | Jaccard of the padded 3-gram sets ≥ 0.25 | 183,167 |
| blocking, pass 2 | A athletes without a pair: B athlete of the same sex at the same Games sharing a whole word | 504,563 candidates |
| step 1, pass 2 | Jaccard ≥ 0.25 | 162,699 |
| step 2 | every word of the shorter name matches a different word of the longer one (≤ 3 letters equal, 4–7 letters edit distance ≤ 1, ≥ 8 letters ≤ 2, first words may be prefixes, a nickname is a second form of the first name) + evidence (same Games and event, or same Games and NOC) + birth years ±1 | — |
| one-to-one | an athlete matches at most one athlete of the other source; the pair best for both is kept | — |

**Decisions:**

| Decision | Pairs |
|---|---|
| match | 129,208 (pass 1: 110,177, pass 2: 19,031) |
| conflict (lost the one-to-one ranking) | 388 |
| review (same event, Jaccard ≥ 0.5, but a word does not match: `Arsenyi` / `Arseniy`, `Rosalind` / `Roz`) | 762 |
| rejected | 215,508 |

Precision, from a hand check of 50 random matches (`docs/er_sample.md`): 49 clearly correct, 1 plausible.

**Why these thresholds — examples from the data:**
- *Jaccard 0.25, not 0.3:* `Lia Henrique da Silva Nicolosi` (A) / `Léia Silva` (B) has Jaccard 0.26 but is the same
  athlete (same event, Games and NOC; both sources have the same impossible weight, see phase 6). Pairs this low
  still have to pass the word rule, so the low threshold costs run time, not precision.
- *Whole-name edit distance is not used for the decision:* among the matches it ranges from 0 to 51 (average 3.8),
  because Source A adds middle names (`laurits teodor christian larsen` / `laurits larsen`: 17).
- *Different words:* `wang fang` / `wang ling` — `fang` is one edit from `wang`, so without the rule that the matched
  words must be different, both words of the short name would "match".
- *Nicknames:* a first version dropped the nickname. It left 2,439 pairs for review (1,713 of them with a nickname)
  and rejected many more with Jaccard < 0.5 (`Thomas Joseph "Tom" Cooke` / `Tom Cooke`). Using the nickname as a
  second form of the first name raised the matches from 121,676 to 129,208 and lowered the review pairs to 762.
- *Birth year:* 360 pairs agree on the whole name, the event, the Games and the NOC, but their birth years differ
  by more than one (`Gustav Casmir`: 1875 in A, 1872 in B). They are matched — two people with the same name in the
  same event for the same country is less likely than a wrong age — and the difference is counted (B is used).

**Duplicates within Source A:** two A ids that both pass against the same B athlete and never took part in the same
Games: 8 pairs, all left for manual review, not merged. Some are real duplicates (`Eric de Bruin` / `Erik de Bruin`),
some are not: `Rhona Wurtele` / `Rhoda Isabella Wurtele-Eaves` pass every test, but Source B lists them as two
athletes with the same birth date (21 January 1922) — twin sisters.

**Integration (`stg_person`, one row per real person):**

| | Persons |
|---|---|
| in both sources | 129,208 |
| only in Source A | 6,363 |
| only in Source B | 26,659 (15,803 of them with Games up to 2016; the rest only 2018–2022) |
| total | 162,230 |

Unmatched athletes are kept, not dropped. Values: the B name (it keeps the accents A deleted); the B birth year
(exact, A's is estimated from the age); height and weight from B if present, else from A.

| Between the sources | Count |
|---|---|
| height missing in A, filled from B / missing in B, filled from A | 623 / 1,773 |
| weight missing in A, filled from B / missing in B, filled from A | 791 / 1,022 |
| height differs (B used) | 114 |
| weight differs (B used) | 191 |
| birth year differs by more than 1 (B used) | 360 |
| A participations of matched persons that are also in B (same person, Games and event) | 243,225 of 258,052 |

## Missing values (phase 7, `sql/07_missing.sql`, runs after phase 8)

After entity resolution filled values from the other source, 51,667 of 162,230 persons still have no height and
52,470 no weight. Dropping them is not an option (Lecture 7: selection bias): almost half of the persons missing
both values were born before 1920 (47.0 %), against 3.1 % of the persons with complete values, so a "complete
cases only" analysis would mostly describe modern athletes.

| Known | Missing | Persons |
|---|---|---|
| height, birth year | weight | 1,863 |
| weight, birth year | height | 1,024 |
| birth year | height and weight | 45,414 |
| no birth year | height and/or weight | 5,238 |

- *Default value:* medal NULL → no medal (phase 5). Domain knowledge gives no default for a height or weight.
- *Mean imputation* (baseline): mean of the person's main sport and sex. Main sport = the sport with the most
  participation rows; Source B's discipline names are mapped to Source A's sports first (`stg_sport_map`, phase 6).
- *KNN imputation:* the k nearest persons of the same sport and sex, Euclidean distance on the known attributes,
  each divided by its standard deviation in the group (variance computed as AVG(x²) − AVG(x)², SQLite has no
  VARIANCE). Candidates are limited to persons born at most 5 years apart (blocking; without it Athletics men compare
  each target with about 13,000 athletes). When only the birth year is known, neighbours at the same distance all
  count (with k = 20 and 30 athletes born in the same year, all 30 are averaged).
- Groups with fewer than 10 known values (demonstration sports such as Ice Stock Sport, Military Ski Patrol,
  Ballooning) are not imputed.

**Evaluation:** every 20th person with complete values (by `person_id`) has the value hidden and imputed; the mean
leaves the person out of its own group. Errors in cm / kg (`stg_impute_eval`):

| Target | Known | mean (sport, sex) MAE | KNN k=1 | k=5 | k=10 | **k=20** | k=30 | k=50 |
|---|---|---|---|---|---|---|---|---|
| height | weight + birth year (n = 5,396) | 5.95 | 5.23 | 4.10 | 3.92 | **3.85** | 3.87 | 3.92 |
| weight | height + birth year (n = 5,396) | 7.85 | 6.92 | 5.50 | 5.34 | **5.24** | 5.23 | 5.31 |
| height | birth year only (n = 5,398) | 5.95 | 5.88 | 5.83 | 5.81 | **5.79** | 5.78 | 5.78 |
| weight | birth year only (n = 5,398) | 7.86 | 7.84 | 7.80 | 7.76 | **7.72** | 7.70 | 7.69 |

- When the other body attribute is known, KNN is much better than the mean (height error −35 %, weight −33 %).
  Small k follows single neighbours too closely, large k drifts back towards the group mean; k = 20 is the best or
  within 0.01 of it.
- When only the birth year is known, KNN is only slightly better than the mean: within one sport and sex, the era
  explains little of the height. For the test persons born before 1940, who are more like the persons actually
  imputed, the gain is a little larger (height MAE 5.73 vs. 6.01, n = 615).
- Caveat: the test persons are mostly modern athletes; the errors for the early athletes, who are most of the
  imputed ones, can be different.

**Result (`stg_person_imputed`, the original columns of `stg_person` stay NULL):**

| Method | Heights | Weights |
|---|---|---|
| KNN k=20 on the other attribute + birth year | 995 | 1,792 |
| KNN k=20 on the birth year | 43,391 | 42,744 |
| mean (sport, sex) | 4,887 | 5,653 |
| not imputed (group too small) | 2,394 | 2,281 |

Checks (0): an imputed value where the original is known; an imputed value outside the range of known values of its
group.

## Populate (phase 10, `sql/09_populate.sql`)

**What is loaded:** all of Source A (1896–2016); all of Source B for 2018–2022; Source B rows of 1896–2016 only when
the event exists in Source A at that Games and the person has no Source A row for it. Events that only Source B
has before 2018 (demonstration and non-medal events) are not loaded: 15,604 of the 269,631 A participations (5.8 %)
do not find their (Games, event) in B after normalizing the names, so a B event with a new name can be an A event
under another name, and loading it would count the event and its medals twice.

| Step | Rows |
|---|---|
| candidate participations from Source A | 269,636 |
| candidate participations from Source B | 50,096 (2018–2022: 25,399; 1896–2016: 24,697) |
| Source B rows of 1896–2016 not loaded | 264,312 |
| rejected by the sex / event-gender rule | 2 (Stamata Revithi and Melpomene, 1896 men's marathon, unofficial) |
| duplicate (person, Games, event) among the loaded rows | 0 |
| persons of entity resolution not loaded (no participation left) | 4,586 (all Source B only) |

The 5 male guides of 1988 are not loaded because their event (a demonstration event) is not in Source A.
Source B ages are computed from the birth date and the start date of the Games; where Source A gives an age for the
same athlete and Games, A's age is used.

**Final tables:**

| Table | Rows |
|---|---|
| country | 238 |
| sport | 71 |
| event | 831 (66 only in Source B, 2018–2022) |
| games | 54 |
| games_event | 6,738 |
| athlete | 157,644 (22,073 without a Source A id, 6,363 without a Source B id) |
| athlete_imputed | 93,990 |
| athlete_games | 219,217 |
| participation | 319,730 (A: 269,636 rows of 135,571 athletes; B: 50,094 rows of 33,074 athletes) |
| match_candidate | 770 (762 A/B review pairs, 8 possible duplicates within Source A) |

**Checks (all 0):** `pragma_foreign_key_check` on the final tables; row-count reconciliation staging → participation
per source (A: 269,636 to load, 269,636 loaded; B: 50,094 to load, 50,094 loaded).

**Medal sanity check:** medals per (Games, NOC), each (event, medal) counted once so a team medal counts once,
compared with Source B's medal tally (1956 Equestrian added to 1956 Summer):

| Period | (Games, NOC) pairs | medals in tally | ours, A rows only | ours, all rows | exact, A only | exact, all | abs. difference, A only | abs. difference, all |
|---|---|---|---|---|---|---|---|---|
| 1896–2016 | 1,667 | 18,939 | 18,901 | 18,923 | 1,523 | 1,528 | 290 | 276 |
| 2018–2022 | 152 | 1,715 | – | 1,713 | – | 150 | – | 2 |

The extra Source B rows of 1896–2016 add 22 medals and bring the counts closer to the tally; they do not double count.

**Constraints proved** (`sql/queries/constraint_demo.sql`, runs in a transaction that is rolled back): duplicate
participation (key), medal 'Platinum' (attribute CHECK), unknown NOC (FK), an event moved to a Games where it was
not held (composite FK to `games_event`), deleting an athlete with participations (FK, reject policy), text in an
INTEGER column (STRICT), BMI below 12 and a value without its source (tuple CHECKs), and the four triggers
(sex/event gender on insert and on update of the athlete, imputing a known value, an alias equal to an own id) are
all rejected. The allowed exception lists the 4 rowing coxswains of 2020.

**Performance note:** the statement that adds the 8 within-Source-A pairs ran for more than 15 minutes: without
statistics the planner started from the 135,000 Source A profiles instead of the 8 pairs. With `CROSS JOIN`
(SQLite keeps that join order) it takes less than 0.1 s.
