"""Opens a connection to db/olympics.db.

Every connection:
  * turns foreign keys on (SQLite ignores them otherwise),
  * registers two helper functions that SQL can call, because SQLite has no built-in versions
    (in PostgreSQL they come from the unaccent and fuzzystrmatch extensions):
      unaccent(text)      -> text without accents, e.g. 'Müller' -> 'Muller'
      levenshtein(a, b)   -> edit distance from Lecture 7
They only compute a value. Every decision (which rows to delete, update or match) is made in SQL.
"""
import sqlite3
import sys
import unicodedata
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from config import DB_PATH  # noqa: E402


def unaccent(text):
    """Unicode NFKD decomposition, then drop the combining marks (the accents)."""
    if text is None:
        return None
    decomposed = unicodedata.normalize("NFKD", text)
    return "".join(ch for ch in decomposed if not unicodedata.combining(ch))


def levenshtein(a, b):
    """Edit distance with the dynamic-programming table from Lecture 7.

    D(i, 0) = i, D(0, j) = j
    D(i, j) = min( D(i-1, j-1) + (0 if a[i] == b[j] else 1),   # copy / substitute
                   D(i-1, j) + 1,                              # delete
                   D(i, j-1) + 1 )                             # insert
    Only two rows of the table are kept in memory.
    """
    if a is None or b is None:
        return None
    n, m = len(a), len(b)
    prev = list(range(m + 1))          # row i = 0: D(0, j) = j
    for i in range(1, n + 1):
        cur = [i] + [0] * m            # D(i, 0) = i
        for j in range(1, m + 1):
            cost = 0 if a[i - 1] == b[j - 1] else 1
            cur[j] = min(prev[j - 1] + cost,   # substitute or copy
                         prev[j] + 1,          # delete
                         cur[j - 1] + 1)       # insert
        prev = cur
    return prev[m]


def connect(path=DB_PATH):
    # isolation_level=None: we write BEGIN / COMMIT ourselves, so each SQL file is one transaction
    conn = sqlite3.connect(path, isolation_level=None)
    conn.execute("PRAGMA foreign_keys = ON")
    conn.create_function("unaccent", 1, unaccent, deterministic=True)
    conn.create_function("levenshtein", 2, levenshtein, deterministic=True)
    return conn
