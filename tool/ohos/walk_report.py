"""Summarize device_walk JSONL files without averaging per-run percentiles."""

import argparse
from collections import defaultdict
import csv
import json
from pathlib import Path
import sys

from frame_metrics import distribution


def summarize(rows):
    entries = {}
    by_step = defaultdict(list)
    for row in rows:
        if row["status"] == "inventory":
            for members in row["entries"].values():
                entries.update(members)
            if "/legal/:kind" in entries:
                del entries["/legal/:kind"]
                entries.update({"/legal/service": "用户协议", "/legal/privacy": "隐私政策"})
            continue
        by_step[row["step"]].append(row)
    for step in [*entries, *(s for s in by_step if s not in entries)]:
        samples = by_step[step]
        visits = [r for r in samples if r["status"] == "visited"]
        animations = [r["metrics"]["animation"] for r in visits if r["metrics"].get("animation")]
        first = [a["gaps_us"][0] for a in animations]
        later = [gap for a in animations for gap in a["gaps_us"][1:]]
        flushes = [a["first_flush_ms"] for a in animations if a.get("first_flush_ms") is not None]
        intervals = first + later
        gaps = distribution(intervals) or {}
        stats = {
            "step": step,
            "label": entries.get(step.removeprefix("back:"), ""),
            "results": " ".join(sorted({r["status"] for r in samples})) or "not_run",
            "content": " ".join(sorted({r.get("content", "") for r in visits})),
            "visits": len(visits),
            "measured": len(animations),
            "intervals": len(intervals),
            "over_12_5_ms": sum(gap > 12500 for gap in intervals),
            "over_25_ms": sum(gap > 25000 for gap in intervals),
            "first_gap_max_ms": max(first) / 1000 if first else None,
            "later_gap_max_ms": max(later) / 1000 if later else None,
            "first_flush_known": len(flushes),
            "flushed_before_start": sum(flush < 0 for flush in flushes),
        }
        for key in ("median_ms", "p95_ms", "max_ms"):
            stats["gap_" + key] = gaps.get(key)
        for part in ("ui", "raster", "build", "layout", "paint", "finalize",
                     "atlas", "atlas_bulk", "gc_new", "gc_old"):
            costs = [duration for r in visits for duration in r["metrics"].get("durations_us", {}).get(part, [])]
            result = distribution(costs) or {}
            stats[part + "_max_ms"] = result.get("max_ms")
            stats[part + "_p95_ms"] = result.get("p95_ms")
        yield stats


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", nargs="+", type=Path)
    args = parser.parse_args()
    rows = [json.loads(line) for file in args.files for line in file.read_text().splitlines() if line.strip()]
    stats = list(summarize(rows))
    if not stats:
        raise SystemExit("empty walk")
    writer = csv.DictWriter(sys.stdout, fieldnames=list(stats[0]))
    writer.writeheader()
    writer.writerows(stats)


if __name__ == "__main__":
    main()
