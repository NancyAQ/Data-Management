"""Paths used by the pipeline, the app and the tests."""
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DB_PATH = ROOT / "db" / "olympics.db"
SQL_DIR = ROOT / "sql"
RAW_DIR = ROOT / "data" / "raw"
SOURCE_A_DIR = RAW_DIR / "source_a"
SOURCE_B_DIR = RAW_DIR / "source_b"
