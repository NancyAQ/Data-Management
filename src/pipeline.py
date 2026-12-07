"""Rebuilds db/olympics.db from scratch.

1. deletes the old database file
2. runs sql/00_setup.sql and sql/01_staging_tables.sql (empty tables)
3. loads every raw CSV file UNCHANGED (all values as text) into its staging table
4. runs the remaining sql/NN_*.sql files in order

Each SQL file runs in its own transaction. On the first error the pipeline stops and prints the file
and the statement that failed. Python never changes a data value: all cleaning is in the SQL files.
"""
import csv
import sqlite3
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from config import DB_PATH, SQL_DIR, SOURCE_A_DIR, SOURCE_B_DIR  # noqa: E402
from db import connect  # noqa: E402

# some fields (e.g. Olympedia descriptions) are longer than the csv module's default limit
csv.field_size_limit(2**31 - 1)

# staging table -> (csv file, header exactly as in the file)
RAW_FILES = {
    "stg_a_athlete_events": (SOURCE_A_DIR / "athlete_events.csv",
        ["ID", "Name", "Sex", "Age", "Height", "Weight", "Team", "NOC", "Games", "Year",
         "Season", "City", "Sport", "Event", "Medal"]),
    "stg_a_noc_regions": (SOURCE_A_DIR / "noc_regions.csv", ["NOC", "region", "notes"]),
    "stg_b_athlete_bio": (SOURCE_B_DIR / "Olympic_Athlete_Bio.csv",
        ["athlete_id", "name", "sex", "born", "height", "weight", "country", "country_noc",
         "description", "special_notes"]),
    "stg_b_event_results": (SOURCE_B_DIR / "Olympic_Athlete_Event_Results.csv",
        ["edition", "edition_id", "country_noc", "sport", "event", "result_id", "athlete",
         "athlete_id", "pos", "medal", "isTeamSport"]),
    "stg_b_games": (SOURCE_B_DIR / "Olympics_Games.csv",
        ["edition", "edition_id", "edition_url", "year", "city", "country_flag_url",
         "country_noc", "start_date", "end_date", "competition_date", "isHeld"]),
    "stg_b_country": (SOURCE_B_DIR / "Olympics_Country.csv", ["noc", "country"]),
    "stg_b_medal_tally": (SOURCE_B_DIR / "Olympic_Games_Medal_Tally.csv",
        ["edition", "edition_id", "year", "country", "country_noc", "gold", "silver",
         "bronze", "total"]),
}

# files that create the empty tables; every other file runs after the CSVs are loaded
BEFORE_LOAD = {"00_setup.sql", "01_staging_tables.sql"}

# files that only run SELECTs for looking at the data; run them with src/run_sql.py instead
REPORT_ONLY = {"02_profile.sql"}


def split_statements(sql_text):
    """Split a SQL file into statements. sqlite3.complete_statement knows about strings,
    comments and trigger bodies (BEGIN ... END), so a ';' inside them does not end a statement."""
    statements, buf = [], ""
    for piece in sql_text.split(";"):
        buf += piece + ";"
        if sqlite3.complete_statement(buf):
            if buf.strip(" \t\r\n;"):
                statements.append(buf.strip())
            buf = ""
    if buf.strip(" \t\r\n;"):
        statements.append(buf.strip())
    return statements


def run_sql_file(conn, path):
    statements = split_statements(path.read_text(encoding="utf-8"))
    start = time.perf_counter()
    conn.execute("BEGIN")
    for stmt in statements:
        try:
            cur = conn.execute(stmt)
            cur.fetchall()  # finish SELECT statements so the next statement can run
        except sqlite3.Error as e:
            conn.execute("ROLLBACK")
            print(f"\nERROR in {path.name}: {e}\nStatement:\n{stmt}\n")
            sys.exit(1)
    conn.execute("COMMIT")
    print(f"  {path.name}: {len(statements)} statements, {time.perf_counter() - start:.1f}s")


def physical_lines(path):
    # universal newlines, so \r-only files are counted correctly; minus the header line
    with open(path, encoding="utf-8-sig", newline=None) as fh:
        return sum(1 for _ in fh) - 1


def load_raw(conn, table, path, expected_header):
    if not path.exists():
        print(f"ERROR: {path} is missing, run python src/download_data.py first")
        sys.exit(1)
    # utf-8-sig removes the byte-order mark at the start of some files; newline='' as the csv docs ask
    with open(path, encoding="utf-8-sig", newline="") as fh:
        reader = csv.reader(fh)
        header = next(reader)
        if header != expected_header:
            print(f"ERROR: header of {path.name} differs from what we expect:\n"
                  f"  file:     {header}\n  expected: {expected_header}")
            sys.exit(1)
        rows, bad = [], []
        for i, row in enumerate(reader, start=1):
            if len(row) != len(header):
                bad.append((i, len(row)))
                continue
            rows.append([i] + row)  # raw_id = record number, then every value as read
    if bad:
        print(f"ERROR: {len(bad)} rows of {path.name} have the wrong number of fields, e.g. {bad[:5]}")
        sys.exit(1)

    placeholders = ",".join("?" * (len(header) + 1))
    conn.execute("BEGIN")
    conn.executemany(f"INSERT INTO {table} VALUES ({placeholders})", rows)
    loaded = conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
    lines = physical_lines(path)
    conn.execute("INSERT INTO stg_load_log (table_name, file_name, csv_records, physical_lines, loaded_rows) "
                 "VALUES (?, ?, ?, ?, ?)", (table, path.name, len(rows), lines, loaded))
    conn.execute("COMMIT")
    note = "" if lines == len(rows) else "  (differs: quoted fields contain line breaks)"
    print(f"  {table}: {loaded:,} rows loaded, {lines:,} lines in file{note}")


def main():
    sys.stdout.reconfigure(encoding="utf-8")  # SQL comments and names contain non-ASCII characters
    total = time.perf_counter()
    if DB_PATH.exists():
        DB_PATH.unlink()
    DB_PATH.parent.mkdir(parents=True, exist_ok=True)
    conn = connect()
    print(f"SQLite {sqlite3.sqlite_version}, building {DB_PATH}")

    sql_files = sorted(SQL_DIR.glob("[0-9][0-9]_*.sql"))
    setup = [f for f in sql_files if f.name in BEFORE_LOAD]
    rest = [f for f in sql_files if f.name not in BEFORE_LOAD and f.name not in REPORT_ONLY]

    print("Setup:")
    for f in setup:
        run_sql_file(conn, f)
    print("Loading raw CSV files:")
    for table, (path, header) in RAW_FILES.items():
        load_raw(conn, table, path, header)
    print("Cleaning and building:")
    for f in rest:
        run_sql_file(conn, f)

    conn.close()
    print(f"Done in {time.perf_counter() - total:.1f}s")


if __name__ == "__main__":
    main()
