"""Match Dart VM events and RenderService surface timestamps on the device clock."""

from collections import defaultdict
from math import ceil
import re
from statistics import median


def surface_times(output):
    """Map presentation to flush (µs). RSSurfaceFps::Dump prints flush:present in ns."""
    frames = {}
    for raw_flush, raw_present in re.findall(r"(?m)^\s*(\d+):(\d+)\s*$", output):
        flush, present = int(raw_flush), int(raw_present)
        if not present:
            continue
        stamp = present // 1000
        submitted = flush // 1000 if 0 < flush <= present else None
        # A conflicting record cannot identify the buffer, but it is still a presentation.
        if stamp in frames and frames[stamp] != submitted:
            submitted = None
        frames[stamp] = submitted
    return frames


def spans(events):
    """Yield complete synchronous slices without pairing different threads."""
    stacks = defaultdict(list)
    for event in sorted(events, key=lambda e: e.get("ts", 0)):
        phase = event["ph"]
        if phase not in ("B", "E", "X"):
            continue
        stack = stacks[event["pid"], event["tid"]]
        if phase == "B":
            stack.append(event)
        elif phase == "X" and "dur" in event:
            yield event["name"], event["ts"], event["dur"]
        elif phase == "E" and stack:
            start = stack.pop()
            if event.get("name") and start["name"] != event["name"]:
                stack.clear()
                continue
            yield start["name"], start["ts"], event["ts"] - start["ts"]


def distribution(us):
    if not us:
        return None
    values = sorted(us)
    return {
        "count": len(values),
        "median_ms": round(median(values) / 1000, 3),
        "p95_ms": values[ceil(len(values) * .95) - 1] / 1000,
        "max_ms": values[-1] / 1000,
    }


def measure(events, frames, origin, end):
    """Keep only selected times and counts. Never copy timeline argument maps."""
    motion = sorted((e["ts"], e["name"]) for e in events
                    if e.get("name") in ("SuperXD.motion.start", "SuperXD.motion.end")
                    and origin <= e["ts"] <= end)
    names = {"Animator::BeginFrame": "ui", "GPURasterizer::Draw": "raster",
             "BUILD": "build", "LAYOUT": "layout", "PAINT": "paint", "FINALIZE TREE": "finalize",
             "CreateGlyphAtlas": "atlas", "BulkUpdateAtlasBitmap": "atlas_bulk",
             "CollectNewGeneration": "gc_new", "CollectOldGeneration": "gc_old"}
    costs = {kind: [] for kind in names.values()}
    starts = {kind: [] for kind in names.values()}
    parallel_batches = 0
    for name, start, duration in spans(events):
        if not origin <= start <= end:
            continue
        if name == "UpdateAtlasBitmap::ParallelPath":
            parallel_batches += 1
        if name in names:
            kind = names[name]
            starts[kind].append(start - origin)
            costs[kind].append(duration)
    stamps = sorted(ts for ts in frames if origin <= ts <= end)
    # The engine's AddCopies count is incremental only. A bulk atlas upload is separate.
    glyph_batches = []
    for event in events:
        if (event.get("name") == "UpdateAtlasBitmap::AddCopies" and event["ph"] in ("B", "X")
                and origin <= event["ts"] <= end):
            count = event.get("args", {}).get("GlyphCount")
            if re.fullmatch(r"[0-9]{1,9}", str(count)):
                glyph_batches.append([event["ts"] - origin, int(count)])
    result = {
        **{key: distribution(values) for key, values in costs.items()},
        "durations_us": costs,
        "starts_us": starts,
        "parallel_batches": parallel_batches,
        "glyph_batches": sorted(glyph_batches),
        "sample_us": end - origin,
        "presented_us": [t - origin for t in stamps],
        "flushed_us": [frames[t] - origin if frames[t] is not None else None for t in stamps],
        "markers": [[ts - origin, name.rsplit(".", 1)[1]] for ts, name in motion],
        "animation": None,
    }
    if len(motion) != 2 or not motion[0][1].endswith(".start") or not motion[1][1].endswith(".end"):
        return result
    begin, finish = motion[0][0], motion[1][0]

    def overlaps(kind):
        # The frame that starts a transition can itself start before the marker.
        return any(origin + t < finish and origin + t + d > begin
                   for t, d in zip(starts[kind], costs[kind]))

    within = [ts for ts in stamps if begin <= ts < finish]
    # Include the first presentation at/after completion, including its full gap.
    after = next((ts for ts in stamps if ts >= finish), None)
    if len(within) < 2 or after is None or not overlaps("ui") or not overlaps("raster"):
        return result
    first_flush = frames[within[0]]
    intervals = [b - a for a, b in zip(within, within[1:] + [after])]
    result["animation"] = {
        **distribution(intervals),
        "duration_ms": (finish - begin) / 1000,
        "first_present_ms": (within[0] - begin) / 1000,
        "first_flush_ms": (first_flush - begin) / 1000 if first_flush is not None else None,
        "over_12_5_ms": sum(gap > 12500 for gap in intervals),
        "over_25_ms": sum(gap > 25000 for gap in intervals),
        "gaps_us": intervals,
    }
    return result
