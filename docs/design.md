# Database design

The final schema is in `sql/08_schema.sql`. This document explains how it was derived: the E/R diagram
(Lecture 4), its translation to tables, the normalization argument (Lectures 5–6), and the constraints. All counts
come from queries in `sql/02_profile.sql`, `sql/05_inconsistency.sql` and `docs/findings.md`.

## 1. E/R diagram

Notation as in Lecture 4: rectangles are entity sets, diamonds are relationships, a double rectangle is a weak
entity set and a double diamond its supporting relationship. An arrow points to the "one" side of a many-one
relationship. Key attributes are underlined in the lecture notation; here they are marked with `*`.

```mermaid
flowchart LR
    Athlete["Athlete<br/>*athlete_id, name, sex,<br/>birth_year, height_cm, weight_kg"]
    Country["Country<br/>*noc, region, notes"]
    Games["Games<br/>*games_id, year, season, is_official"]
    Sport["Sport<br/>*sport_id, name"]
    Event[["Event (weak)<br/>*gender, *name"]]
    Imputed[["ImputedValue (weak)<br/>*attribute, value, method"]]

    Participates{"Participates<br/>medal, team_name"}
    Attends{"Attends<br/>age"}
    Held{"Held<br/>city"}
    BelongsTo{{"BelongsTo"}}
    Of{{"Of"}}
    Hosts{"Hosts"}

    Athlete --- Participates
    Event --- Participates
    Games --- Participates
    Participates --> Country

    Athlete --- Attends
    Games --- Attends

    Games --- Held
    Event --- Held

    Event --- BelongsTo
    BelongsTo --> Sport

    Imputed --- Of
    Of --> Athlete

    Games --- Hosts
    Hosts --> Country
```

| Element | Kind | Why |
|---|---|---|
| Athlete | entity | one row per real person after entity resolution (phase 8) |
| Country | entity | NOC codes with region; key `noc` |
| Games | entity | one Summer or Winter Games; `(year, season)` is a second key |
| Sport | entity | shared by many events; the app filters by it |
| Event | **weak entity** of Sport via BelongsTo | an event name is only unique within a sport: 48 (gender, name) pairs occur in more than one sport (`1,000 metres` in Speed Skating and Short Track Speed Skating). Key: sport + gender + name |
| ImputedValue | **weak entity** of Athlete via Of | an imputed height or weight exists only for its athlete; key: athlete + attribute |
| Participates | **multiway** relationship Athlete × Event × Games → Country | an athlete takes part in one event at one Games for exactly one NOC (arrow to Country); attributes medal and team name |
| Attends | relationship Athlete × Games | the age belongs to the athlete *at a Games*, not to each event (FD 5 below) |
| Held | relationship Games × Event | which events took place at a Games, and where (FD 7 below) |
| Hosts | many-one Games → Country | the host NOC (from Source B's games file) |

Not in the diagram: `athlete_alias` and `match_candidate`, which hold the results of entity resolution for the
app's review screen (section 5).

## 2. From the E/R diagram to tables (Lecture 4 rules)

| E/R element | Rule | Table |
|---|---|---|
| Athlete, Country, Games, Sport | entity set → table with its attributes | `athlete`, `country`, `games`, `sport` |
| Event (weak) | weak entity → table with the owner's key in its key | `event(event_id, sport_id, gender, name)` with `UNIQUE(sport_id, gender, name)` |
| ImputedValue (weak) | same | `athlete_imputed(athlete_id, attribute, value, method)`, key `(athlete_id, attribute)` |
| BelongsTo, Of | supporting relationship → no table (the FK in the weak entity's table) | `event.sport_id`, `athlete_imputed.athlete_id` |
| Hosts (many-one) | merged into the "many" side | `games.host_noc` |
| Attends | many-many → table with both keys + attributes | `athlete_games(athlete_id, games_id, age)` |
| Held | many-many → table with both keys + attributes | `games_event(games_id, event_id, city)` |
| Participates | multiway → table with the keys of all entities; Country is determined by the other three, so it is not in the key | `participation(athlete_id, games_id, event_id, noc, team_name, medal)`, key `(athlete_id, games_id, event_id)` |

**Surrogate key for event.** The weak-entity key `(sport_id, gender, name)` stays as a `UNIQUE` constraint, but
`participation`, the largest table, references events through a short integer `event_id` instead of three columns.

**Composite foreign keys = inclusion dependencies.** `participation(athlete_id, games_id)` references
`athlete_games`, and `participation(games_id, event_id)` references `games_event`. So a participation can only exist
if the athlete attended these Games and the event was held at these Games.

**Provenance.** Each participation stores its `source` (A or B) and `source_row_id` (the `raw_id` of the staging
row); each athlete stores `source_a_id`, `source_b_id` and, per value, which source it came from. Together with the
`stg_dq_*` logs, any final row can be traced back to its raw CSV line.

## 3. Normalization (Lectures 5–6)

### The flat relation

Source A's file is one relation:

`R(ID, Name, Sex, Age, Height, Weight, Team, NOC, Games, Year, Season, City, Sport, Event, Medal)`

### Functional dependencies

Each one was checked on the data (`GROUP BY lhs HAVING COUNT(DISTINCT rhs) > 1`, after the repairs of phases 5–6).
A dependency that holds in the data is only used if it is also a real-world rule:

| # | FD | Violations | Used? |
|---|---|---|---|
| 1 | `ID → Name, Sex, Height, Weight` | 0 | yes |
| 2 | `Games → Year, Season` | 0 | yes |
| 3 | `Year, Season → Games` | 0 | yes |
| 4 | `Event → Sport` | 0 | yes |
| 5 | `ID, Games → Age` | 0 | yes |
| 6 | `ID, Games, Event → Team, NOC, Medal` | 0 (after the key repair of phase 6: 95 rows) | yes (the key) |
| 7 | `Games, Event → City` | 0 | yes |
| – | `Games → City` | 1 (1956: Melbourne, and Stockholm for the equestrian events) | no: violated |
| – | `ID → NOC` | 1,570 athletes | no: athletes change country |
| – | `Team → NOC` | 43 teams | no: mixed teams of early Games |
| – | `ID, Games → NOC` | 0 in A, but 69 in Source B (e.g. John Pius Boland, 1896, tennis for GBR and, in a doubles team with a German partner, for GER) | no: holds in A by chance, not a real-world rule |

`ID → Height, Weight` holds because Source A stores one height and weight per athlete, not per Games; the final
schema keeps it that way.

### Key and BCNF violations

The closure of `{ID, Games, Event}` under FDs 1–7 contains every attribute, and no smaller set does (`Event` and
`Games` are needed because an athlete takes part in many events and many Games; `ID` because an event has many
athletes). So `{ID, Games, Event}` is a key (as is `{ID, Year, Season, Event}`, by FD 3).

R is not in BCNF: the left sides of FDs 1, 2, 3, 4, 5 and 7 are not superkeys (e.g. `ID` alone does not determine
`Event`). It is not even in 2NF (FD 1 has part of the key on its left side).

### BCNF decomposition, step by step

At each step take a violating FD `X → Y`, split `R` into `R1 = X ∪ Y` and `R2 = R − (Y − X)`:

| Step | Violating FD | New relation | What remains |
|---|---|---|---|
| 1 | FD 1 `ID → Name, Sex, Height, Weight` | `Athlete(ID, Name, Sex, Height, Weight)` | `(ID, Age, Team, NOC, Games, Year, Season, City, Sport, Event, Medal)` |
| 2 | FD 2 `Games → Year, Season` | `Games(Games, Year, Season)` — also FD 3 lives here; both sides are keys, so it is in BCNF | `(ID, Age, Team, NOC, Games, City, Sport, Event, Medal)` |
| 3 | FD 4 `Event → Sport` | `Event(Event, Sport)` | `(ID, Age, Team, NOC, Games, City, Event, Medal)` |
| 4 | FD 5 `ID, Games → Age` | `AthleteGames(ID, Games, Age)` | `(ID, Team, NOC, Games, City, Event, Medal)` |
| 5 | FD 7 `Games, Event → City` | `GamesEvent(Games, Event, City)` | `Participation(ID, Games, Event, Team, NOC, Medal)` |

`Participation` has only FD 6, whose left side is its key, so it is in BCNF; every other relation has one FD
(or two keys, for Games) with a key on the left. Country data (`NOC → region, notes`) was already a separate file
in Source A and becomes `Country(NOC, Region, Notes)`.

The result is the same as the E/R translation: `Athlete` → `athlete`, `Games` → `games`, `Event` → `event` (+ `sport`
for the sport names), `AthleteGames` → `athlete_games`, `GamesEvent` → `games_event`, `Participation` →
`participation`. The E/R design and the normalization agree, which is a good check of both.

### Lossless join: the chase

Abbreviations: `N` = Name, Sex, Height, Weight; `YS` = Year, Season; `T` = Team, NOC, Medal.
One row per relation of the decomposition; `a` = known value, `b` = unknown:

| | ID | N | Games | YS | Event | Sport | Age | City | T |
|---|---|---|---|---|---|---|---|---|---|
| Athlete | a | a | b | b | b | b | b | b | b |
| Games | b | b | a | a | b | b | b | b | b |
| Event | b | b | b | b | a | a | b | b | b |
| AthleteGames | a | b | a | b | b | b | a | b | b |
| GamesEvent | b | b | a | b | a | b | b | a | b |
| Participation | a | b | a | b | a | b | b | b | a |

Apply the FDs to the Participation row:
- FD 1 (`ID → N`): it agrees with the Athlete row on ID (`a`) → N becomes `a`
- FD 2 (`Games → YS`): agrees with the Games row on Games → YS becomes `a`
- FD 4 (`Event → Sport`): agrees with the Event row on Event → Sport becomes `a`
- FD 5 (`ID, Games → Age`): agrees with the AthleteGames row on ID and Games → Age becomes `a`
- FD 7 (`Games, Event → City`): agrees with the GamesEvent row on Games and Event → City becomes `a`

The Participation row is now all `a`, so the decomposition is **lossless**: joining the six tables gives back
exactly the original relation.

### Dependency preservation

Every FD lies inside one relation: FD 1 in Athlete, FDs 2–3 in Games, FD 4 in Event, FD 5 in AthleteGames, FD 7 in
GamesEvent, FD 6 in Participation. So each FD can be checked on one table (here: by its primary or unique key), and
the decomposition is **dependency-preserving**. 3NF synthesis is not needed: BCNF already gives both properties.

## 4. Constraints (Lecture 4)

**Keys.** Every table has a primary key; second keys are `UNIQUE` (`games(year, season)`,
`event(sport_id, gender, name)`, `athlete.source_a_id`, `athlete.source_b_id`, `athlete_alias(source, source_id)`).

**Types.** All tables are `STRICT` (SQLite specific): a value of the wrong type is rejected
(`cannot store TEXT value in INTEGER column athlete.birth_year`). A normal SQLite table would store it silently.

**Attribute-level CHECKs** (bounds from the data after cleaning):

| Column | CHECK | Data |
|---|---|---|
| `athlete.height_cm` | 120–230 | 127–226 |
| `athlete.weight_kg` | 25–250 | 25–214 |
| `athlete.birth_year` | 1800–2015 | 1828–2009 |
| `athlete_games.age` | 10–100 | 10–97 |
| `participation.medal` | Gold / Silver / Bronze, NULL = no medal | |
| `event.gender` | M / W / X | |
| `country.noc` | three upper-case letters | |

`country.region` may be NULL: 7 codes are not countries (ROT and EOR refugee teams, AIN, MIX, IFR, COR, UNK).

**Tuple-level CHECKs** on `athlete`: at least one source id; a value and its source are NULL together; and
BMI ≥ 12 when both height and weight are known (the rule of phase 6; the lowest BMI after merging is 12.3).

**Foreign key policies.** The default (reject) unless there is a reason:

| Foreign key | ON UPDATE | ON DELETE | Why |
|---|---|---|---|
| `participation.noc`, `games.host_noc` → country | CASCADE | reject | NOC codes do change (Source A has `SIN`, the events use `SGP`); deleting a country with participations is a mistake |
| `event.sport_id` → sport | CASCADE | reject | |
| `participation(athlete_id, games_id)` → athlete_games, `athlete_games.athlete_id` → athlete | CASCADE | reject | merging two athletes can move rows to the kept id; deleting an athlete who still has participations would lose results, so the merge must move them first |
| `participation(games_id, event_id)` → games_event | reject | reject | |
| `athlete_imputed.athlete_id` → athlete | CASCADE | CASCADE | an imputed value means nothing without its athlete |
| `match_candidate.athlete_id_1/2` → athlete | CASCADE | CASCADE | when one athlete of a pair is merged away, the pair is decided; the decision is kept in `athlete_alias` |
| `athlete_alias.athlete_id` → athlete | CASCADE | reject | the history of merges must not disappear |

Foreign keys are only enforced with `PRAGMA foreign_keys = ON`; `src/db.py` sets it on every connection.

## 5. Triggers instead of assertions

Most DBMSs, SQLite included, have no `CREATE ASSERTION` (Lecture 4). Rules that read more than one table are
triggers that abort the change with `RAISE(ABORT, ...)`:

1. **Sex matches the event gender** — men in `M` events, women in `W` events, anyone in `X` events.
   Exception from the data: a rowing coxswain may be of either sex (2020: three men coxed women's eights and one
   woman the men's eight; `Eights` and `Coxed` events). An assertion is checked whenever any table it reads changes, so there are three triggers:
   insert of a participation, update of a participation's athlete or event, update of an athlete's sex.
   Source B has 7 more mismatches before 2018: 5 male guides of blind skiers in a 1988 demonstration event and
   2 women who ran the 1896 men's marathon unofficially. They are not exceptions to the rule but cases outside it
   (a guide is not a competitor; the runners were not official entrants), so the trigger does not allow them.
   When the tables are filled (`sql/09_populate.sql`) the guides are not loaded because their event is not in
   Source A, and the two runners are rejected (`stg_final_part.reject_reason`).
2. **An imputed value only where the original is missing** (`athlete_imputed` vs `athlete`).
3. **A source id is either an athlete's own id or an alias**, never both (`athlete_alias` vs `athlete`), so a merge
   that forgets to clear the merged athlete's id is rejected.

All were tested: the valid rows go in, and a woman in a men's 100 m, a man in a women's 100 m, a sex change that
breaks a past participation, an imputation of a known value and an alias equal to an own id are rejected
(the same tests go into `sql/queries/constraint_demo.sql` in phase 10).

## 6. Other decisions

- **One row per real person.** Entity resolution (phase 8) merges the two sources; `athlete` has both source ids.
  The B name is used (it keeps the accents that Source A deleted), the B birth year (exact) and B's height and weight
  when both sources have one (Source B is the maintained one); the A value is used when B has none.
- **Imputed values in their own table.** `athlete.height_cm` stays NULL when unknown; `athlete_imputed` holds the
  estimate and the method (phase 7). A query must join it on purpose, so imputed values are never used silently.
- **Medals per athlete, not per team.** `participation.medal` is stored per athlete (each member of a team gets
  the medal). The medal table counts one medal per (Games, event, NOC, medal) — phase 11.
- **No stored derived values.** The Games name (`2016 Summer`) is `year || ' ' || season`; it is not stored, so it
  cannot disagree with the year and season.
