# Olympic Games Explorer – Data Management Project

Data Management course project (Ben-Gurion University, Fall 2026–27).
Nancy Abu Qrienat and Marah Mahajna.

We integrate two public Olympic datasets (sports-reference 1896–2016 and Olympedia 1896–2022) into one
SQLite database. All cleaning, deduplication, entity resolution and repair is done **in SQL**; Python only
downloads the files, loads them unchanged into staging tables, runs the SQL files in order and runs the app.

## Repository layout

```
data/raw/source_a/   sports-reference CSVs (downloaded, not committed)
data/raw/source_b/   Olympedia CSVs (downloaded, not committed)
db/                  olympics.db is built here (not committed)
sql/                 00_setup.sql … 11_views.sql, run in order by the pipeline
sql/queries/         representative queries, one per file
sql/tests/           SQL checks, each must return 0 rows
src/                 config, db connection, download, pipeline, benchmark, CLI app
docs/                findings, design, performance, responsible data, datasheet
report/              final report (LaTeX)
tests/               pytest runner for sql/tests
```

## How to run

Requires Python 3.10+ (we use the SQLite that ships with Python, 3.39 or newer).

```bash
python -m venv .venv
# Windows: .venv\Scripts\activate    Linux/macOS: source .venv/bin/activate
pip install -r requirements.txt

python src/download_data.py   # downloads both datasets into data/raw/
python src/pipeline.py        # rebuilds db/olympics.db from scratch
pytest                        # runs the SQL checks in sql/tests/
python src/app.py             # starts the command-line app
```
