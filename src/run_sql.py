"""Runs a SQL file against db/olympics.db and prints the result of every SELECT as a small table.

Used for read-only files: sql/02_profile.sql and the files in sql/queries/.
Each query in the file can have a comment line '-- name: ...' right above it; that name is printed as a title.
A statement with the comment '-- expect: error' must be rejected by the database (constraint demos): the error is
printed, and if the statement succeeds the script stops with an error.

    python src/run_sql.py sql/02_profile.sql
    python src/run_sql.py sql/queries/witness_most_medals.sql
"""
import sqlite3
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from db import connect  # noqa: E402
from pipeline import split_statements  # noqa: E402

MAX_ROWS = 40


def title_of(stmt):
    for line in stmt.splitlines():
        if line.strip().lower().startswith("-- name:"):
            return line.split(":", 1)[1].strip()
    return None


def print_table(cols, rows):
    shown = rows[:MAX_ROWS]
    text = [[("NULL" if v is None else str(v)) for v in r] for r in shown]
    widths = [min(60, max([len(c)] + [len(r[i]) for r in text])) for i, c in enumerate(cols)]
    print(" | ".join(c.ljust(w) for c, w in zip(cols, widths)))
    print("-+-".join("-" * w for w in widths))
    for r in text:
        print(" | ".join(v[:60].ljust(w) for v, w in zip(r, widths)))
    if len(rows) > MAX_ROWS:
        print(f"... {len(rows) - MAX_ROWS} more rows")
    print(f"({len(rows)} rows)\n")


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(1)
    sys.stdout.reconfigure(encoding="utf-8")  # Windows console default cannot print names like 'Łukasz'
    path = Path(sys.argv[1])
    conn = connect()
    for stmt in split_statements(path.read_text(encoding="utf-8")):
        name = title_of(stmt)
        expect_error = "-- expect: error" in stmt.lower()
        try:
            cur = conn.execute(stmt)
        except sqlite3.Error as e:
            if not expect_error:
                raise
            print(f"=== {name}\nrejected: {e}\n")
            continue
        if expect_error:
            conn.close()
            sys.exit(f"=== {name}\nNOT rejected, but it should have been")
        if cur.description:
            if name:
                print(f"=== {name}")
            print_table([d[0] for d in cur.description], cur.fetchall())
    conn.close()


if __name__ == "__main__":
    main()
