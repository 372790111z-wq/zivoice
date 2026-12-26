"""Create a new, private 0.1.18-compatible export. Never edit a running profile."""
import argparse
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "native"))
from update_worker import export


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("database", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    records, terms = export(args.database, args.output)
    print(f"Verified {records} records and {terms} dictionary entries. Original database retained.")
