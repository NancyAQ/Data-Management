"""Download the two Olympic datasets into data/raw/.

Source A: sports-reference (heesoo37) -> data/raw/source_a/
Source B: Olympedia (josephcheng123456) -> data/raw/source_b/

First tries kagglehub (public datasets, no login). If that fails, falls back to the
authors' public GitHub copies of the same data. Files that already exist are skipped,
so the script can be run again safely. Files are copied byte for byte, never changed.
"""
import shutil
import sys
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from config import SOURCE_A_DIR, SOURCE_B_DIR  # noqa: E402

SOURCES = {
    "A": {
        "kaggle": "heesoo37/120-years-of-olympic-history-athletes-and-results",
        "dir": SOURCE_A_DIR,
        "files": ["athlete_events.csv", "noc_regions.csv"],
        "github": "https://raw.githubusercontent.com/rgriff23/Olympic_history/master/data/",
    },
    "B": {
        "kaggle": "josephcheng123456/olympic-historical-dataset-from-olympediaorg",
        "dir": SOURCE_B_DIR,
        # the two files we need come first; the others are kept in case we need them later
        "files": ["Olympic_Athlete_Bio.csv", "Olympic_Athlete_Event_Results.csv",
                  "Olympics_Games.csv", "Olympics_Country.csv", "Olympic_Results.csv",
                  "Olympic_Games_Medal_Tally.csv"],
        "github": "https://raw.githubusercontent.com/josephwccheng/olympedia_web_scraping/main/data/",
    },
}

# which copy was used for each source, printed at the end (goes into the README / datasheet)
used_copy = {}


def all_present(src):
    return all((src["dir"] / f).exists() for f in src["files"])


def from_kaggle(name, src):
    try:
        import kagglehub
    except ImportError:
        print("  kagglehub is not installed")
        return False
    try:
        path = Path(kagglehub.dataset_download(src["kaggle"]))
    except Exception as e:  # kaggle may refuse without a login
        print(f"  kaggle download failed: {e}")
        return False
    found = {p.name: p for p in path.rglob("*.csv")}
    for f in src["files"]:
        target = src["dir"] / f
        if target.exists():
            continue
        if f in found:
            shutil.copyfile(found[f], target)
    used_copy[name] = f"kaggle: {src['kaggle']}"
    return True


def from_github(name, src):
    ok = True
    for f in src["files"]:
        target = src["dir"] / f
        if target.exists():
            continue
        url = src["github"] + f
        try:
            urllib.request.urlretrieve(url, target)
        except Exception as e:
            print(f"  could not download {url}: {e}")
            ok = False
    used_copy[name] = f"github: {src['github']}"
    return ok


def count_rows(path):
    # counts physical lines; the pipeline compares this with the rows the csv module reads
    with open(path, "rb") as fh:
        return sum(1 for _ in fh) - 1


def main():
    for name, src in SOURCES.items():
        src["dir"].mkdir(parents=True, exist_ok=True)
        print(f"Source {name}:")
        if all_present(src):
            print("  all files already there, skipping download")
            used_copy[name] = "already downloaded"
        else:
            from_kaggle(name, src)
            if not all_present(src):
                print("  some files still missing, trying the public GitHub copy")
                from_github(name, src)

        for f in src["files"]:
            p = src["dir"] / f
            if p.exists():
                print(f"  {f}: {count_rows(p):,} lines (without header)")
            else:
                print(f"  MISSING: {f} -> download it by hand from "
                      f"https://www.kaggle.com/datasets/{src['kaggle']} into {src['dir']}")

    print("\nCopy used:")
    for name, how in used_copy.items():
        print(f"  Source {name}: {how}")


if __name__ == "__main__":
    main()
