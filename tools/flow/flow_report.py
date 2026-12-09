"""Turns the output of tools/flow/flow_validation.py (the summary lines it prints) into the table for docs/flow-model.md.

Usage: python tools/flow/flow_report.py FULL.txt [LOAD.txt ...]
"""
import re
import statistics
import sys

LINE = re.compile(r"(.{56})\s+load\s+(\S+)\s+worst exit\s+(\d+)% \(([^)]*)\)\s+worst machine\s+(\d+)% \(([^)]*)\)\s+recipes\s+(\d+)%\s+drift\s+(\S+)")


def rows_of(path):
    rows = []
    for line in open(path, encoding="utf-8"):
        match = LINE.match(line)
        if match:
            rows.append({"name": match.group(1).strip(), "load": match.group(2), "exit": int(match.group(3)), "machine": int(match.group(5)),
                         "recipes": int(match.group(7))})
    return rows


def summary(rows):
    exits = [r["exit"] for r in rows]
    recipes = [r["recipes"] for r in rows]
    return (f"{len(rows)} designs: every exit within 5% in {sum(1 for e in exits if e <= 5)}, within 15% in {sum(1 for e in exits if e <= 15)}; "
            f"crafts per recipe within 5% in {sum(1 for r in recipes if r <= 5)}, within 15% in {sum(1 for r in recipes if r <= 15)}; "
            f"median worst-exit error {statistics.median(exits):.0f}%")


def main() -> int:
    for path in sys.argv[1:]:
        rows = rows_of(path)
        print(f"\n### {path}\n{summary(rows)}\n")
        print("| Design | worst exit | worst machine | recipe sums |\n|---|---|---|---|")
        for row in rows:
            print(f"| {row['name']} | {row['exit']}% | {row['machine']}% | {row['recipes']}% |")
    return 0


if __name__ == "__main__":
    sys.exit(main())
